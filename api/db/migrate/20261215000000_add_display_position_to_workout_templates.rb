class AddDisplayPositionToWorkoutTemplates < ActiveRecord::Migration[8.1]
  def change
    add_column :workout_templates, :display_position, :integer
    add_check_constraint :workout_templates, "display_position > 0"
    # Allow two workouts to exchange places in one transaction.
    add_unique_constraint :workout_templates, :display_position, deferrable: :deferred
  end
end
