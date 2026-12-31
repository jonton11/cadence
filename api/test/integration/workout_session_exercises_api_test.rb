require "test_helper"

class WorkoutSessionExercisesApiTest < AuthenticatedApiTest
  test "corrects a pending exercise without reusing weights from the previous unit" do
    row = start_session.exercises.first
    option = row.workout_template_exercise_option
    original = option.starting_load_value
    incline_press.update!(load_type: "machine_stack")
    assert_equal original, option.reload.starting_load_value
    assert_nil option.planned_working_load_value
    assert_equal "lb", row.reload.selected_exercise_load_type

    patch "/api/v1/workout_session_exercises/#{row.id}", params: {
      workout_session_exercise: { workout_template_exercise_option_id: option.id,
                                  selected_exercise_load_type: "machine_stack", lock_version: row.lock_version }
    }
    assert_response :success
    assert_equal "machine_stack", row.reload.selected_exercise_load_type
    assert_nil row.planned_working_load_value
    assert_nil row.progression_increment
    assert row.workout_session_sets.all? { |set| set.planned_load_value.nil? }

    get "/api/v1/workout_templates/#{template.id}"
    assert_response :success
    future = response.parsed_body.dig("workout_template", "slots", 0, "exercise_options", 0)
    assert_nil future.fetch("planned_working_load_value")
    assert_empty future.fetch("planned_session_sets")
    assert_equal "machine_stack", future.dig("exercise", "load_type")
    option.update!(starting_load_value: 4)
    assert_equal 4, option.reload.planned_working_load_value
  end

  test "an invalid unit leaves the original exercise and sets untouched" do
    row = start_session.exercises.first
    before = row.attributes
    sets = row.workout_session_sets.map(&:attributes)
    patch "/api/v1/workout_session_exercises/#{row.id}", params: {
      workout_session_exercise: { workout_template_exercise_option_id: substitute_option.id,
                                  selected_exercise_load_type: "unknown", lock_version: row.lock_version }
    }
    assert_response :unprocessable_content
    assert_equal before, row.reload.attributes
    assert_equal sets, row.workout_session_sets.map(&:attributes)
  end

  test "an offline swap preserves its logged unit even if the definition changes before replay" do
    row = start_session.exercises.first
    smith_press.update!(load_type: "machine_stack")
    patch "/api/v1/workout_session_exercises/#{row.id}", params: {
      workout_session_exercise: { workout_template_exercise_option_id: substitute_option.id,
                                  selected_exercise_load_type: "lb", lock_version: row.lock_version }
    }
    assert_response :success
    assert_equal "lb", row.reload.selected_exercise_load_type
    assert_nil row.planned_working_load_value
    assert_equal "machine_stack", smith_press.reload.load_type
  end

  test "changing the definition leaves finished results intact and isolates progression" do
    row = start_session.exercises.first
    set = row.workout_session_sets.last
    set.update!(actual_reps: 8, actual_load_value: 60, completion_state: "completed", completed_at: Time.current)
    start_session.update!(status: "completed", completed_at: Time.current)
    before = set.attributes
    incline_press.update!(name: "Machine Press", load_type: "machine_stack")
    option = row.workout_template_exercise_option.reload
    assert_equal "lb", row.reload.selected_exercise_load_type
    assert_equal "Incline Dumbbell Press", row.selected_exercise_name
    assert_equal before, set.reload.attributes
    next_row = WorkoutSessions::Start.call(workout_template: template.reload).exercises.first
    assert_equal "machine_stack", next_row.selected_exercise_load_type
    assert next_row.workout_session_sets.all? { |s| s.planned_load_value.nil? }
    option.update!(starting_load_value: 3)
    Progression::RecalculateFromHistory.call(workout_template_exercise_option: option)
    assert_equal 3, option.reload.planned_working_load_value
  end

  test "substitutes a pending session exercise and recalculates planned loads" do
    session_exercise = start_session.exercises.first
    warmup, working = session_exercise.workout_session_sets.to_a

    patch "/api/v1/workout_session_exercises/#{session_exercise.id}", params: {
      workout_session_exercise: {
        workout_template_exercise_option_id: substitute_option.id,
        lock_version: session_exercise.lock_version
      }
    }

    assert_response :success
    body = response.parsed_body.fetch("workout_session_exercise")
    assert_equal substitute_option.id, body.fetch("workout_template_exercise_option_id")
    assert_equal smith_press.id, body.fetch("selected_exercise_id")
    assert_equal "Incline Smith Press", body.dig("selected_exercise", "name")
    assert_equal 80.0, body.fetch("planned_working_load_value")
    assert_equal 10.0, body.fetch("progression_increment")
    assert_equal 1, body.fetch("lock_version")
    assert_equal 40.0, body.dig("workout_session_sets", 0, "planned_load_value")
    assert_equal 80.0, body.dig("workout_session_sets", 1, "planned_load_value")
    assert_equal BigDecimal("40"), warmup.reload.planned_load_value
    assert_equal BigDecimal("80"), working.reload.planned_load_value
  end

  test "does not substitute after a set has been performed" do
    session_exercise = start_session.exercises.first
    session_exercise.workout_session_sets.first.update!(
      actual_reps: 6,
      actual_load_value: 30,
      completion_state: "completed",
      completed_at: Time.current
    )

    patch "/api/v1/workout_session_exercises/#{session_exercise.id}", params: {
      workout_session_exercise: {
        workout_template_exercise_option_id: substitute_option.id,
        lock_version: session_exercise.lock_version
      }
    }

    assert_response :unprocessable_content
    assert_equal "workout_session_sets", response.parsed_body.dig("errors", 0, "field")
    assert_equal incline_press.id, session_exercise.reload.selected_exercise_id
  end

  test "does not substitute a completed session" do
    session = start_session
    session.update!(status: "completed", completed_at: Time.current)
    session_exercise = session.exercises.first

    patch "/api/v1/workout_session_exercises/#{session_exercise.id}", params: {
      workout_session_exercise: {
        workout_template_exercise_option_id: substitute_option.id,
        lock_version: session_exercise.lock_version
      }
    }

    assert_response :unprocessable_content
    assert_equal "workout_session", response.parsed_body.dig("errors", 0, "field")
    assert_equal incline_press.id, session_exercise.reload.selected_exercise_id
  end

  test "does not substitute an option from another template slot" do
    session_exercise = start_session.exercises.first
    other_template = create_template(name: "Other Upper")
    other_option = other_template.slots.first.exercise_options.create!(
      position: 2,
      exercise: smith_press,
      progression_increment: 10
    )

    patch "/api/v1/workout_session_exercises/#{session_exercise.id}", params: {
      workout_session_exercise: {
        workout_template_exercise_option_id: other_option.id,
        lock_version: session_exercise.lock_version
      }
    }

    assert_response :unprocessable_content
    assert_equal "workout_template_exercise_option_id", response.parsed_body.dig("errors", 0, "field")
    assert_equal incline_press.id, session_exercise.reload.selected_exercise_id
  end

  test "returns conflict for a stale session exercise" do
    session_exercise = start_session.exercises.first
    stale_lock_version = session_exercise.lock_version
    session_exercise.update!(label: "Changed")

    patch "/api/v1/workout_session_exercises/#{session_exercise.id}", params: {
      workout_session_exercise: {
        workout_template_exercise_option_id: substitute_option.id,
        lock_version: stale_lock_version
      }
    }

    assert_response :conflict
    assert_equal "lock_version", response.parsed_body.dig("errors", 0, "field")
    assert_equal "stale", response.parsed_body.dig("errors", 0, "code")
    assert_equal incline_press.id, session_exercise.reload.selected_exercise_id
  end

  private

  def start_session
    @start_session ||= WorkoutSessions::Start.call(workout_template: template)
  end

  def template
    @template ||= create_template(name: "Upper Body").tap do |workout_template|
      workout_template.slots.first.exercise_options.create!(
        position: 2,
        exercise: smith_press,
        starting_load_value: 80,
        progression_increment: 10
      )
    end
  end

  def substitute_option
    template.slots.first.exercise_options.find_by!(exercise: smith_press)
  end

  def create_template(name:)
    workout_template = WorkoutTemplate.create!(name:)
    slot = workout_template.slots.create!(
      position: 1,
      label: "Upper Chest Press",
      default_exercise: incline_press,
      rest_seconds: 180
    )
    slot.exercise_options.create!(
      position: 1,
      exercise: incline_press,
      is_default: true,
      starting_load_value: 60,
      progression_increment: 5
    )
    slot.set_prescriptions.create!(
      position: 1,
      set_type: "warmup",
      rep_min: 4,
      rep_max: 6,
      load_strategy: "percentage_of_working_load",
      load_value: 50
    )
    slot.set_prescriptions.create!(
      position: 2,
      set_type: "working",
      rep_min: 5,
      rep_max: 8,
      load_strategy: "working_load"
    )
    workout_template
  end

  def incline_press
    @incline_press ||= Exercise.create!(
      name: "Incline Dumbbell Press",
      primary_muscle_group: "Chest",
      load_type: "lb"
    )
  end

  def smith_press
    @smith_press ||= Exercise.create!(
      name: "Incline Smith Press",
      primary_muscle_group: "Chest",
      load_type: "lb"
    )
  end
end
