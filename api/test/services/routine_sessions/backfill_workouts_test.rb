require "test_helper"

class RoutineSessions::BackfillWorkoutsTest < ActiveSupport::TestCase
  setup do
    @finished = 3.days.ago.change(usec: 0)
    @session = RoutineSession.create!(routine_name: "Daily mobility", status: "completed",
                                      started_at: @finished - 10.minutes, completed_at: @finished)
    @exercise = Exercise.create!(name: "Renamed movement", load_type: "lb")
    @item = @session.items.create!(exercise: @exercise, exercise_name: "Original movement",
                                   position: 1, target_mode: "reps", sets: 3, target_reps: 8, completed_at: @finished)
  end

  test "preserves historical checks without inventing sets or changing the source" do
    source = [ @session.attributes, @item.attributes ]
    @session.items.create!(position: 2, exercise_name: "Deleted movement",
                           target_mode: "completion_only", completed_at: @finished)
    assert_no_difference -> { WorkoutSessionSet.count } do
      RoutineSessions::BackfillWorkouts.call
    end

    assert_equal source, [ @session.reload.attributes, @item.reload.attributes ]
    workout = @session.workout_session
    assert_equal [ @session.started_at, @finished, "completed" ], [ workout.started_at, workout.completed_at, workout.status ]
    row = workout.exercises.sole
    assert_equal [ @item.id, @exercise.id, "Original movement" ],
                 [ row.routine_session_item_id, row.selected_exercise_id, row.selected_exercise_name ]
    assert_equal 2, @session.items.count
    assert_nil @item.set_results
  end

  test "repairs a missing link and leaves existing rows alone on subsequent releases" do
    workout = @session.create_workout_session!(workout_template_name: @session.routine_name, status: "completed",
                                               started_at: @session.started_at, completed_at: @finished)
    assert_no_difference -> { WorkoutSession.count } do
      RoutineSessions::BackfillWorkouts.call
    end
    row = workout.exercises.sole
    original = [ workout.attributes, row.attributes ]
    assert_no_difference [ -> { WorkoutSession.count }, -> { WorkoutSessionExercise.count } ] do
      RoutineSessions::BackfillWorkouts.call
    end
    assert_equal original, [ workout.reload.attributes, row.reload.attributes ]
  end
end
