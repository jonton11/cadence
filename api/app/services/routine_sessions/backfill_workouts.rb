module RoutineSessions
  class BackfillWorkouts
    def self.call
      missing_items = RoutineSessionItem.where.not(exercise_id: nil).where.missing(:workout_session_exercise)
      missing_sessions = RoutineSession.where.missing(:workout_session)
      candidates = missing_sessions.or(
        RoutineSession.left_joins(:workout_session).where(id: missing_items.select(:routine_session_id))
      )
      candidates.find_each do |session|
        session.with_lock { AttachWorkout.call(session) }
      end

      raise "Incomplete routine workout backfill" if candidates.exists?
    end
  end
end
