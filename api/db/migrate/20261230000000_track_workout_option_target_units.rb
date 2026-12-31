class TrackWorkoutOptionTargetUnits < ActiveRecord::Migration[8.1]
  def change
    add_column :workout_template_exercise_options, :target_load_type, :string
    add_check_constraint :workout_template_exercise_options,
                         "target_load_type IN ('lb', 'kg', 'machine_stack', 'plate_count', 'bodyweight', 'bodyweight_plus_added', 'assisted', 'none')",
                         name: "workout_template_options_target_load_type_valid"
  end
end
