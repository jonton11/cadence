module HealthMetrics
  class Daily
    KINDS = %w[steps active_energy sleep_duration].freeze

    def initialize(user:, kind:, zone:)
      @metrics = user.health_metrics.where(kind:)
      @kind = kind
      @zone = zone
      @now = zone.now
    end

    def rows
      days = (0..6).map { |offset| now.to_date - offset }
      values = kind == "sleep_duration" ? nights(days) : totals(days)
      days.map { |day| { date: day.iso8601, value: values[day]&.to_f } }
    end

    private

    attr_reader :metrics, :kind, :zone, :now

    def totals(days)
      first = days.last.in_time_zone(zone)
      # Use the indexed end time to bound the scan. Match the phone's strict
      # sample-start policy and accumulate before rounding for display.
      metrics.where(ended_at: first..now, started_at: first..now)
        .pluck(:started_at, :value).each_with_object({}) do |(start, value), result|
          day = start.in_time_zone(zone).to_date
          result[day] = result.fetch(day, 0) + value
        end
    end

    def nights(days)
      windows = days.to_h do |day|
        midnight = day.in_time_zone(zone)
        [ day, [ midnight.yesterday.change(hour: 18), [ midnight.change(hour: 12), now ].min ] ]
      end
      intervals = metrics.where(ended_at: windows.fetch(days.last).first..now)
        .order(:started_at).pluck(:started_at, :ended_at)

      windows.transform_values do |start, finish|
        cursor = start
        seconds = 0
        intervals.each do |left, right|
          break if left >= finish

          from = [ left, cursor ].max
          to = [ right, finish ].min
          next unless to > from

          seconds += to - from
          cursor = to
        end
        seconds / 60.0 if seconds.positive?
      end
    end
  end
end
