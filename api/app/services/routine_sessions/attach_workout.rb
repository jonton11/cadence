module RoutineSessions
  # Called inside the start transaction or under a lock on an existing session.
  class AttachWorkout
    def self.call(session, units: {})
      workout = session.workout_session || session.create_workout_session!(
        workout_template_name: session.routine_name, status: session.status,
        started_at: session.started_at, completed_at: session.completed_at,
        created_at: session.created_at, updated_at: session.updated_at
      )
      session.items.includes(:exercise, :workout_session_exercise).each do |item|
        next unless item.exercise_id
        next if item.workout_session_exercise

        workout.exercises.create!(
          routine_session_item: item, selected_exercise: item.exercise, position: item.position,
          label: item.exercise_name, selected_exercise_name: item.exercise_name,
          selected_exercise_load_type: units.fetch(item.id, item.exercise.load_type), rest_seconds: 0,
          status: item.completed_at ? "completed" : "pending", created_at: item.created_at, updated_at: item.updated_at
        )
      end
      workout
    end
  end
end
