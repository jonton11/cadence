class ShareWorkoutSessionsWithRoutines < ActiveRecord::Migration[8.1]
  ACTUALS = "workout_session_sets_actuals_match_completion_state"
  PERFORMED = "completion_state IN ('completed', 'attempted_but_target_not_met') AND completed_at IS NOT NULL"
  UNLOGGED = "completion_state IN ('pending', 'not_performed') AND actual_reps IS NULL " \
             "AND actual_load_value IS NULL AND completed_at IS NULL"

  def change
    add_reference :workout_sessions, :routine_session, type: :uuid, foreign_key: true, index: { unique: true }
    change_column_null :workout_sessions, :workout_template_id, true
    add_check_constraint :workout_sessions, "num_nonnulls(workout_template_id, routine_session_id) = 1",
                         name: "workout_session_single_source"
    add_reference :workout_session_exercises, :routine_session_item, type: :uuid, foreign_key: true, index: { unique: true }

    change_column_null :workout_session_sets, :target_rep_min, true
    change_column_null :workout_session_sets, :target_rep_max, true
    add_column :workout_session_sets, :measurement, :string, null: false, default: "reps"
    add_column :workout_session_sets, :target_seconds, :integer
    add_column :workout_session_sets, :actual_seconds, :integer
    add_check_constraint :workout_session_sets, <<~SQL.squish, name: "workout_set_measurement"
      (measurement = 'reps' AND target_rep_min IS NOT NULL AND target_rep_max IS NOT NULL
       AND target_seconds IS NULL AND actual_seconds IS NULL)
      OR (measurement = 'open_reps' AND target_rep_min IS NULL AND target_rep_max IS NULL
          AND target_seconds IS NULL AND actual_seconds IS NULL)
      OR (measurement = 'seconds' AND target_rep_min IS NULL AND target_rep_max IS NULL AND actual_reps IS NULL
          AND (target_seconds IS NULL OR target_seconds > 0) AND (actual_seconds IS NULL OR actual_seconds >= 0))
    SQL
    remove_check_constraint :workout_session_sets,
                            "(#{PERFORMED} AND actual_reps IS NOT NULL) OR (#{UNLOGGED})", name: ACTUALS
    add_check_constraint :workout_session_sets,
                         "(#{PERFORMED} AND num_nonnulls(actual_reps, actual_seconds) = 1) " \
                         "OR (#{UNLOGGED} AND actual_seconds IS NULL)", name: ACTUALS
  end
end
