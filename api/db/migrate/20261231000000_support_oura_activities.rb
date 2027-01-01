class SupportOuraActivities < ActiveRecord::Migration[8.1]
  MANUAL_KINDS = "kind IN ('basketball', 'rest_day', 'recovery', 'other')".freeze

  def up
    add_reference :activities, :manual_activity, type: :uuid, foreign_key: { to_table: :activities }, index: { unique: true }
    add_column :activities, :workout_type, :string
    add_column :activities, :duration_seconds, :float
    add_column :activities, :average_bpm, :float
    add_column :activities, :active_kcal, :float
    add_column :activities, :distance_m, :float

    remove_check_constraint :activities, name: "activities_kind_valid"
    add_check_constraint :activities, <<~SQL.squish, name: "activities_kind_valid"
      (source = 'manual' AND #{MANUAL_KINDS})
      OR (source <> 'manual' AND kind <> '' AND kind NOT IN ('rest_day', 'recovery'))
    SQL
    remove_check_constraint :activities, name: "activities_source_valid"
    add_check_constraint :activities, <<~SQL.squish, name: "activities_source_valid"
      (source = 'manual' AND workout_type IS NULL AND manual_activity_id IS NULL)
      OR (source = 'oura' AND workout_type IS NOT NULL
          AND ended_at IS NOT NULL AND ended_at > started_at
          AND duration_seconds IS NOT NULL AND duration_seconds > 0
          AND (manual_activity_id IS NULL OR manual_activity_id <> id))
    SQL
  end

  def down
    # Fail atomically if a rollback would discard any imported history.
    remove_check_constraint :activities, name: "activities_source_valid"
    add_check_constraint :activities, "source = 'manual'", name: "activities_source_valid"
    remove_check_constraint :activities, name: "activities_kind_valid"
    add_check_constraint :activities, MANUAL_KINDS, name: "activities_kind_valid"
    remove_reference :activities, :manual_activity, foreign_key: { to_table: :activities }
    remove_columns :activities, :workout_type, :duration_seconds, :average_bpm, :active_kcal, :distance_m
  end
end
