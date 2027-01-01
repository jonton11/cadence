module Activities
  class Create
    Result = Struct.new(:activity, :created, keyword_init: true)

    def self.call(...)
      new(...).call
    end

    def initialize(attributes:, source: "manual")
      @activity = Activity.new(attributes.merge(source:))
    end

    def call
      # Serialize matching in the single-owner journal, including offline replays.
      Current.user.with_lock do
        prior = Activity.find_by(id: activity.id) if activity.id
        next Result.new(activity: prior, created: false) if prior

        activity.validate!
        if activity.source == "oura"
          duplicate = nearby(Activity.oura.where(workout_type: activity.workout_type)).find do |other|
            overlap(other) >= 0.8 * [ span(activity), span(other) ].max
          end
          next Result.new(activity: duplicate, created: false) if duplicate

          activity.manual_activity = matching(Activity.combined.manual)
          activity.save!
        else
          activity.save!
          if %w[basketball other].include?(activity.kind)
            matching(Activity.oura.where(manual_activity_id: nil))&.update!(manual_activity: activity)
          end
        end
        Result.new(activity:, created: true)
      end
    end

    private

    attr_reader :activity

    def nearby(scope)
      start = activity.started_at
      scope.where(kind: activity.kind, started_at: (start - 1.day)..(start + 1.day)).order(:started_at).limit(500)
    end

    def matching(scope)
      nearby(scope).select do |other|
        shorter = [ span(activity), span(other) ].min
        if shorter.positive?
          overlap(other) >= shorter / 2
        else
          (activity.started_at - other.started_at).abs <= 5.minutes
        end
      end.min_by { |other| (activity.started_at - other.started_at).abs }
    end

    def overlap(other)
      [ activity.ended_at, other.ended_at ].min - [ activity.started_at, other.started_at ].max
    end

    def span(row)
      row.ended_at ? row.ended_at - row.started_at : 0
    end
  end
end
