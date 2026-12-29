class ShareWorkoutSessionsWithRoutines < ActiveRecord::Migration[8.1]
  class Source < ActiveRecord::Base
    self.table_name = "routine_sessions"
  end

  class Item < ActiveRecord::Base
    self.table_name = "routine_session_items"
    belongs_to :exercise, class_name: "ShareWorkoutSessionsWithRoutines::Movement", optional: true
  end

  class Movement < ActiveRecord::Base
    self.table_name = "exercises"
  end

  class Session < ActiveRecord::Base
    self.table_name = "workout_sessions"
  end

  class Row < ActiveRecord::Base
    self.table_name = "workout_session_exercises"
  end

  class Result < ActiveRecord::Base
    self.table_name = "workout_session_sets"
  end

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

    reversible do |direction|
      direction.up { backfill }
      direction.down { remove_projections }
    end
  end

  private

  def backfill
    Session.reset_column_information
    Row.reset_column_information
    Source.find_each do |source|
      session = Session.create!(
        routine_session_id: source.id, workout_template_name: source.routine_name, status: source.status,
        started_at: source.started_at, completed_at: source.completed_at,
        created_at: source.created_at, updated_at: source.updated_at
      )
      Item.where(routine_session_id: source.id).includes(:exercise).each do |item|
        # A deleted exercise or a historical check has no recoverable performance.
        next unless item.exercise

        Row.create!(
          workout_session_id: session.id, routine_session_item_id: item.id, selected_exercise_id: item.exercise_id,
          position: item.position, label: item.exercise_name, selected_exercise_name: item.exercise_name,
          selected_exercise_load_type: item.exercise.load_type, rest_seconds: 0,
          status: item.completed_at ? "completed" : "pending", created_at: item.created_at, updated_at: item.updated_at
        )
      end
    end
  end

  def remove_projections
    sessions = Session.where.not(routine_session_id: nil)
    rows = Row.where(workout_session_id: sessions.select(:id))
    if Result.where(workout_session_exercise_id: rows.select(:id)).exists?
      raise ActiveRecord::IrreversibleMigration, "Routine sets have been logged. Keep this schema to preserve them."
    end

    # Only derived session snapshots are removed. The original checklist remains intact.
    sessions.find_each(&:destroy!)
  end
end
