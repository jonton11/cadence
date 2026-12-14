module Progression
  class RecalculateFromHistory
    COMPLETED_STATUS = "completed"

    def self.call(...)
      new(...).call
    end

    def initialize(workout_template_exercise_option:)
      @workout_template_exercise_option = workout_template_exercise_option
    end

    def call
      workout_template_exercise_option.update!(
        calculated_next_load_value: next_load_from_latest_completion
      )
      workout_template_exercise_option
    end

    private

    attr_reader :workout_template_exercise_option

    def next_load_from_latest_completion
      session_exercise = latest_completed_session_exercise
      return if session_exercise.nil?

      CalculateNextTarget.call(session_exercise:).next_load_value
    end

    def latest_completed_session_exercise
      completed_session_exercises.reorder(
        workout_sessions: { started_at: :desc, created_at: :desc },
        workout_session_exercises: { position: :desc }
      ).first
    end

    def completed_session_exercises
      workout_template_exercise_option
        .workout_session_exercises
        .joins(:workout_session)
        .includes(:workout_session_sets)
        .where(workout_sessions: { status: COMPLETED_STATUS })
    end
  end
end
