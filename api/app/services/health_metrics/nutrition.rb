module HealthMetrics
  class Nutrition
    INTAKE = HealthMetric::NUTRITION_UNITS.keys.freeze
    KINDS = (INTAKE + %w[body_weight body_fat_percentage]).freeze

    def initialize(user:, zone:)
      @metrics = user.health_metrics.where(kind: KINDS)
      @zone = zone
    end

    def rows
      now = @zone.now
      dates = (0...30).map { |offset| now.to_date - offset }
      window = dates.last.in_time_zone(@zone)..now
      days = dates.index_with { KINDS.index_with(nil) }

      # Multiple meals can share a timestamp. Sum each distinct sample once,
      # but keep only the last body measurement on each local calendar day.
      @metrics.where(ended_at: window, started_at: window).order(:started_at, :created_at, :id)
        .pluck(:started_at, :kind, :value).each do |start, kind, value|
          row = days.fetch(start.in_time_zone(@zone).to_date)
          row[kind] = INTAKE.include?(kind) ? (row[kind] || 0) + value : value
        end

      days.map { |date, row| row.transform_values { |value| value&.to_f }.merge(date: date.iso8601) }
    end
  end
end
