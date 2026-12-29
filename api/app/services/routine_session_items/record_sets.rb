module RoutineSessionItems
  # Translate the phone's full item snapshot into the normal workout set transitions.
  # The caller holds the session lock and advances the item's optimistic lock.
  class RecordSets
    def initialize(item, results, recorded_at:)
      @item = item
      @exercise = item.workout_session_exercise
      @results = results
      @recorded_at = recorded_at
    end

    def call
      invalid! unless exercise
      if item.target_mode == "completion_only"
        # A skipped check has no invented reps, duration or load.
        invalid! unless results == { "1" => { "skipped" => true, "unit" => exercise.selected_exercise_load_type } }
      end
      invalid! unless (results.size == (item.sets || 1)) == item.completed_at.present?
      invalid! if results.value?(nil)
      previous = item.set_results || {}
      rows = exercise.workout_session_sets.index_by { |set| set.position.to_s }
      (previous.keys | results.keys).each do |position|
        result = results[position]
        next if previous[position] == result

        invalid! unless position.to_i.to_s == position && position.to_i.between?(1, item.sets || 1)
        attributes = attributes_for(result)
        row = rows[position] || build_set(position.to_i)
        WorkoutSessionSets::Update.call(workout_session_set: row, attributes:, completed_at: recorded_at)
      end
    end

    private

    attr_reader :item, :exercise, :results, :recorded_at

    def build_set(position)
      reps = item.target_reps unless timed?
      exercise.workout_session_sets.build(
        position:, set_type: "working", load_strategy: "none",
        measurement: timed? ? "seconds" : (reps ? "reps" : "open_reps"),
        target_rep_min: reps, target_rep_max: reps, target_seconds: timed? ? item.target_duration_seconds : nil
      )
    end

    def attributes_for(result)
      return { completion_state: "pending" } if result.nil?

      invalid! unless result.is_a?(Hash) && result["unit"] == exercise.selected_exercise_load_type
      return { completion_state: "not_performed" } if result.except("unit") == { "skipped" => true }

      invalid! unless result.except("unit", "value", "load").empty?
      value = result["value"]
      load = result["load"]
      invalid! unless value.is_a?(Integer) && value.between?(0, 2_147_483_647)
      invalid! unless load.nil? || (load.is_a?(Numeric) && load.finite? && load.between?(0, 99_999_999.99) && load.round(2) == load)
      target = timed? ? item.target_duration_seconds : item.target_reps
      state = value < (target || 1) ? "attempted_but_target_not_met" : "completed"
      { completion_state: state, actual_load_value: load, (timed? ? :actual_seconds : :actual_reps) => value }
    end

    def timed?
      item.target_mode == "duration"
    end

    def invalid!
      item.errors.add(:set_results, "must match the exercise, planned sets and completion status")
      raise ActiveRecord::RecordInvalid, item
    end
  end
end
