class AllowExercisesWithoutMuscleGroups < ActiveRecord::Migration[8.1]
  def change
    remove_check_constraint :exercises, "primary_muscle_group <> ''", name: "exercises_primary_muscle_group_present"
  end
end
