require "test_helper"

class RoutineSessionsApiTest < AuthenticatedApiTest
  test "an offline start retains removed exercises, units and targets after a later edit" do
    routine = create_routine
    item = routine.items.last
    payload = start_payload(routine)
    row_id = SecureRandom.uuid
    payload[:routine_session].merge!(routine_name: routine.name, items: [
      { id: row_id, routine_item_id: item.id, exercise_id: item.exercise_id, exercise_name: "Dead Bug",
        load_type: "lb", target_mode: "reps", sets: 1, target_reps: 8, notes: "Each side" }
    ])
    item.exercise.update!(load_type: "machine_stack")
    item.destroy!
    routine.update!(name: "New name")
    post "/api/v1/routine_sessions", params: payload, as: :json
    assert_response :created
    row = RoutineSessionItem.find(row_id)
    assert_equal "lb", response.parsed_body.dig("routine_session", "items", 0, "load_type")
    assert_nil row.routine_item_id
    assert_equal "Daily Rehab", row.routine_session.routine_name
    assert_equal 8, row.target_reps
    assert_equal "Each side", row.notes
    assert_equal "lb", row.workout_session_exercise.selected_exercise_load_type
    result = { "1" => { "unit" => "lb", "load" => 15, "value" => 0 } }
    patch "/api/v1/routine_session_items/#{row_id}", params: {
      routine_session_item: { completed: true, set_results: result, lock_version: 0 }
    }, as: :json
    assert_response :success
    assert_equal result, row.reload.set_results
  end

  test "invalid snapshot rolls back the whole routine start" do
    routine = create_routine
    payload = start_payload(routine)
    payload[:routine_session][:routine_name] = routine.name
    payload[:routine_session][:items].each_with_index do |row, index|
      row.merge!(id: SecureRandom.uuid, exercise_id: routine.items[index].exercise_id,
                 exercise_name: "Stretch", load_type: "none", target_mode: "duration")
    end
    payload[:routine_session][:items].last[:exercise_id] = SecureRandom.uuid
    assert_no_difference [ -> { RoutineSession.count }, -> { RoutineSessionItem.count }, -> { WorkoutSession.count } ] do
      post "/api/v1/routine_sessions", params: payload, as: :json
    end
    assert_response :unprocessable_content
  end

  test "removing a planned movement preserves saved results and queued edit versions" do
    session = start_session
    row = session.items.last
    result = { "1" => { "unit" => "lb", "load" => 25, "value" => 6 } }
    patch "/api/v1/routine_session_items/#{row.id}", params: {
      routine_session_item: { completed: false, set_results: result, lock_version: 0 }
    }, as: :json
    assert_response :success
    version = row.reload.lock_version
    patch "/api/v1/routines/#{session.routine_id}", params: {
      routine: { lock_version: 0, items: [ { id: session.items.first.routine_item_id } ] }
    }, as: :json
    assert_response :success
    assert_nil row.reload.routine_item_id
    assert_equal version, row.lock_version
    assert_equal result, row.set_results
  end

  test "starts a routine session from a client-generated snapshot" do
    routine = create_routine
    session_id = SecureRandom.uuid
    item_ids = routine.items.index_with { SecureRandom.uuid }

    assert_difference -> { RoutineSession.count }, 1 do
      assert_difference -> { RoutineSessionItem.count }, 2 do
        post "/api/v1/routine_sessions", params: start_payload(routine, session_id:, item_ids:)
      end
    end

    assert_response :created
    session = response.parsed_body.fetch("routine_session")
    assert_equal session_id, session.fetch("id")
    assert_equal "Daily Rehab", session.fetch("routine_name")
    assert_equal "active", session.fetch("status")
    assert_equal item_ids.values, session.fetch("items").map { |item| item.fetch("id") }
    assert_equal [ "Hip Rotation", "Dead Bug" ], session.fetch("items").map { |item| item.fetch("exercise_name") }
  end

  test "replaying a routine start does not duplicate history" do
    routine = create_routine
    session_id = SecureRandom.uuid
    payload = start_payload(routine, session_id:)

    post "/api/v1/routine_sessions", params: payload
    assert_response :created

    assert_no_difference [ -> { RoutineSession.count }, -> { RoutineSessionItem.count } ] do
      post "/api/v1/routine_sessions", params: payload
    end

    assert_response :success
    assert_equal session_id, response.parsed_body.dig("routine_session", "id")
  end

  test "does not start an archived routine" do
    routine = create_routine
    routine.update!(archived_at: Time.current)

    post "/api/v1/routine_sessions", params: start_payload(routine)

    assert_response :not_found
    assert_equal "routine_id", response.parsed_body.dig("errors", 0, "field")
  end

  test "tracks set results including zero without overwriting history or accepting inconsistent completion" do
    item = start_session.items.last
    url = "/api/v1/routine_session_items/#{item.id}"
    save = lambda do |results, completed, version|
      patch url, params: { routine_session_item: { completed:, set_results: results, lock_version: version } }, as: :json
    end

    weighted = { "1" => { "value" => 0, "load" => 12.5, "unit" => "lb" }, "3" => { "value" => 7, "unit" => "lb" } }
    [ { "load" => -1 }, { "unit" => "unknown" }, { "value" => -2 } ].each do |invalid|
      save.call({ "1" => weighted["1"].merge(invalid) }, false, 0)
      assert_response :unprocessable_content
    end
    save.call(weighted, false, 0)
    assert_response :success
    assert_equal(weighted, response.parsed_body.dig("routine_session_item", "set_results"))
    assert_nil item.reload.completed_at
    save.call({}, false, 0)
    assert_response :conflict
    [ { "4" => 8 }, { "1" => -1 }, { "0" => 3 }, [] ].each do |invalid|
      save.call(invalid, false, 1)
      assert_response :unprocessable_content
    end
    save.call({ "2" => 9 }, true, 1)
    assert_response :unprocessable_content
    save.call(weighted.merge("2" => { "value" => 8, "unit" => "lb" }, "3" => { "unit" => "lb", "skipped" => true }), true, 1)
    assert_response :success
    assert_not_nil item.reload.completed_at
    rows = item.workout_session_exercise.workout_session_sets
    assert_equal %w[attempted_but_target_not_met completed not_performed], rows.map(&:completion_state)
    assert_equal [ 0, 8, nil ], rows.map(&:actual_reps)
    assert_equal 12.5, rows.first.actual_load_value
    save.call({}, false, 2)
    assert_response :success
    assert_equal({}, item.reload.set_results)
    assert_nil item.completed_at
  end

  test "timed routine sets share workout storage without becoming reps or advancing the split" do
    routine = create_routine
    routine.items.last.update!(target_mode: "duration", target_duration_seconds: 30, target_reps: nil, sets: 1)
    session = RoutineSessions::Start.call(routine:, attributes: { id: SecureRandom.uuid, started_at: Time.current }).routine_session
    item = session.items.last
    result = { "1" => { "unit" => "lb", "value" => 25, "load" => 5 } }
    patch "/api/v1/routine_session_items/#{item.id}", params: {
      routine_session_item: { completed: true, set_results: result, lock_version: 0 }
    }, as: :json
    assert_response :success
    assert_equal result, response.parsed_body.dig("routine_session_item", "set_results")
    row = item.reload.workout_session_exercise.workout_session_sets.sole
    assert_equal [ 30, 25, nil, nil ], [ row.target_seconds, row.actual_seconds, row.target_rep_min, row.actual_reps ]
    assert_equal "attempted_but_target_not_met", row.completion_state
    assert_equal item.exercise_id, row.workout_session_exercise.selected_exercise_id

    RoutineSessionItems::Update.call(routine_session_item: session.items.first, attributes: { completed: true, lock_version: 0 })
    RoutineSessions::Complete.call(routine_session: session, attributes: { lock_version: 0 })
    workout = session.reload.workout_session
    assert_equal "completed", workout.status
    assert_equal session.completed_at, workout.completed_at
    assert_empty workout.exercises.first.workout_session_sets
    get "/api/v1/workout_sessions"
    assert_response :success
    assert_empty response.parsed_body.fetch("workout_sessions")
    get "/api/v1/workout_sessions/#{workout.id}"
    assert_response :not_found
    patch "/api/v1/workout_session_sets/#{row.id}", params: {
      workout_session_set: { actual_reps: 4, lock_version: row.lock_version }
    }
    assert_response :not_found
    assert_equal 25, row.reload.actual_seconds
  end

  test "rejects a partial replacement without dropping the previous results" do
    item = start_session.items.last
    url = "/api/v1/routine_session_items/#{item.id}"
    results = { "1" => { "value" => 8, "unit" => "lb" } }
    patch url, params: { routine_session_item: { completed: false, set_results: results, lock_version: 0 } }, as: :json
    assert_response :success
    patch url, params: { routine_session_item: { completed: true, lock_version: 1 } }, as: :json
    assert_response :unprocessable_content
    patch url, params: { routine_session_item: { completed: false, lock_version: 1,
                                               set_results: { "2" => { "value" => 8, "unit" => "kg" } } } }, as: :json
    assert_response :unprocessable_content
    assert_equal results, item.reload.set_results
    assert_equal 1, item.lock_version
  end

  test "updates checklist completion and detects stale writes" do
    session = start_session
    item = session.items.first

    patch "/api/v1/routine_session_items/#{item.id}", params: {
      routine_session_item: {
        completed: true,
        completed_at: "2026-10-07T18:00:00Z",
        lock_version: item.lock_version
      }
    }

    assert_response :success
    completed_item = response.parsed_body.fetch("routine_session_item")
    assert_equal "2026-10-07T18:00:00.000Z", completed_item.fetch("completed_at")
    assert_equal 1, completed_item.fetch("lock_version")

    patch "/api/v1/routine_session_items/#{item.id}", params: {
      routine_session_item: { completed: false, lock_version: item.lock_version }
    }

    assert_response :conflict
    assert_equal "stale", response.parsed_body.dig("errors", 0, "code")
  end

  test "requires checklist completion state" do
    item = start_session.items.first

    patch "/api/v1/routine_session_items/#{item.id}", params: {
      routine_session_item: { lock_version: item.lock_version }
    }

    assert_response :unprocessable_content
    assert_equal "completed", response.parsed_body.dig("errors", 0, "field")
  end

  test "requires every checklist item before completing a routine" do
    session = start_session

    patch "/api/v1/routine_sessions/#{session.id}", params: {
      routine_session: { status: "completed", lock_version: session.lock_version }
    }

    assert_response :unprocessable_content
    assert_equal "Complete every routine item before finishing", response.parsed_body.dig("errors", 0, "message")
  end

  test "completes and lists immutable routine history" do
    session = start_session
    complete_items(session)

    patch "/api/v1/routine_sessions/#{session.id}", params: {
      routine_session: {
        status: "completed",
        completed_at: "2026-10-07T18:15:00Z",
        lock_version: session.lock_version
      }
    }

    assert_response :success
    completed_session = response.parsed_body.fetch("routine_session")
    assert_equal "completed", completed_session.fetch("status")
    assert_equal "2026-10-07T18:15:00.000Z", completed_session.fetch("completed_at")

    session.routine.update!(name: "Changed Routine")
    session.items.first.exercise.update!(name: "Changed Exercise")

    get "/api/v1/routine_sessions"

    assert_response :success
    history = response.parsed_body.fetch("routine_sessions")
    assert_equal [ session.id ], history.map { |entry| entry.fetch("id") }
    assert_equal "Daily Rehab", history.first.fetch("routine_name")
    assert_equal "Hip Rotation", history.first.dig("items", 0, "exercise_name")
    assert_equal({ "limit" => 50, "offset" => 0, "total" => 1 }, response.parsed_body.fetch("meta"))
  end

  test "does not change completed routine history" do
    session = start_session
    complete_items(session)
    session.update!(status: "completed", completed_at: Time.current)
    item = session.items.first.reload

    patch "/api/v1/routine_session_items/#{item.id}", params: {
      routine_session_item: { completed: false, lock_version: item.lock_version }
    }

    assert_response :unprocessable_content
    assert_equal "Completed routine history cannot be changed", response.parsed_body.dig("errors", 0, "message")
    assert_not_nil item.reload.completed_at
  end

  test "does not complete routine history more than once" do
    session = start_session
    complete_items(session)
    original_completed_at = Time.utc(2026, 10, 7, 18, 15)
    session.update!(status: "completed", completed_at: original_completed_at)

    patch "/api/v1/routine_sessions/#{session.id}", params: {
      routine_session: {
        status: "completed",
        completed_at: "2026-10-08T18:15:00Z",
        lock_version: session.lock_version
      }
    }

    assert_response :unprocessable_content
    assert_equal "Completed routine history cannot be changed", response.parsed_body.dig("errors", 0, "message")
    assert_equal original_completed_at, session.reload.completed_at
  end

  test "rejects invalid timestamps" do
    routine = create_routine

    post "/api/v1/routine_sessions", params: start_payload(routine, started_at: "not-a-time")

    assert_response :unprocessable_content
    assert_equal "started_at", response.parsed_body.dig("errors", 0, "field")
  end

  private

  def create_routine
    routine = Routine.create!(name: "Daily Rehab")
    routine.items.create!(
      exercise: Exercise.create!(name: "Hip Rotation", primary_muscle_group: "Hips", load_type: "none"),
      position: 1,
      target_mode: "completion_only"
    )
    routine.items.create!(
      exercise: Exercise.create!(name: "Dead Bug", primary_muscle_group: "Core", load_type: "lb"),
      position: 2,
      target_mode: "reps",
      sets: 3,
      target_reps: 8,
      notes_override: "Each side"
    )
    routine
  end

  def start_session
    routine = create_routine
    RoutineSessions::Start.call(
      routine:,
      attributes: { id: SecureRandom.uuid, started_at: Time.current }
    ).routine_session
  end

  def start_payload(routine, session_id: SecureRandom.uuid, item_ids: {}, started_at: "2026-10-07T17:30:00Z")
    {
      routine_session: {
        id: session_id,
        routine_id: routine.id,
        started_at:,
        items: routine.items.map do |item|
          { id: item_ids[item], routine_item_id: item.id }.compact
        end
      }
    }
  end

  def complete_items(session)
    session.items.each do |item|
      RoutineSessionItems::Update.call(
        routine_session_item: item,
        attributes: { completed: true, lock_version: item.lock_version }
      )
    end
  end
end
