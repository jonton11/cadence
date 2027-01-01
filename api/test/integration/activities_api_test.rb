require "test_helper"

class ActivitiesApiTest < AuthenticatedApiTest
  test "lists activities newest first with pagination metadata" do
    create_activity(kind: "rest_day", started_at: Time.zone.parse("2026-10-06 12:00:00"))
    create_activity(kind: "basketball", started_at: Time.zone.parse("2026-10-07 18:00:00"))

    get "/api/v1/activities", params: { limit: 1 }

    assert_response :success
    body = response.parsed_body
    assert_equal [ "basketball" ], body.fetch("activities").map { |activity| activity.fetch("kind") }
    assert_equal({ "limit" => 1, "offset" => 0, "total" => 2 }, body.fetch("meta"))
  end

  test "creates a manual activity" do
    id = SecureRandom.uuid

    assert_difference -> { Activity.count }, 1 do
      post "/api/v1/activities", params: activity_payload(id:)
    end

    assert_response :created
    activity = response.parsed_body.fetch("activity")
    assert_equal id, activity.fetch("id")
    assert_equal "basketball", activity.fetch("kind")
    assert_equal "manual", activity.fetch("source")
    assert_equal "2026-10-07T18:00:00.000Z", activity.fetch("started_at")
    assert_equal "2026-10-07T19:12:00.000Z", activity.fetch("ended_at")
    assert_equal [ "Lower Body", "Cardio" ], activity.fetch("focus_tags")
    assert_equal "Pickup game", activity.fetch("notes")
  end

  test "replays a client identified activity without duplication" do
    id = SecureRandom.uuid
    payload = activity_payload(id:)

    post "/api/v1/activities", params: payload

    assert_response :created
    assert_no_difference -> { Activity.count } do
      post "/api/v1/activities", params: payload
    end
    assert_response :success
    assert_equal id, response.parsed_body.dig("activity", "id")
  end

  test "does not accept a client supplied source" do
    payload = activity_payload
    payload[:activity][:source] = "oura"

    post "/api/v1/activities", params: payload

    assert_response :created
    assert_equal "manual", response.parsed_body.dig("activity", "source")
  end

  test "returns validation errors" do
    post "/api/v1/activities", params: {
      activity: { kind: "run", started_at: "2026-10-07T18:00:00Z" }
    }

    assert_response :unprocessable_content
    assert_includes response.parsed_body.fetch("errors"), {
      "field" => "kind",
      "code" => "inclusion",
      "message" => "Kind is not included in the list"
    }
  end

  test "returns a field error for an invalid timestamp" do
    post "/api/v1/activities", params: {
      activity: { kind: "recovery", started_at: "tonight" }
    }

    assert_response :unprocessable_content
    assert_equal "started_at", response.parsed_body.dig("errors", 0, "field")
    assert_equal "invalid", response.parsed_body.dig("errors", 0, "code")
  end

  test "shows an activity" do
    activity = create_activity(kind: "recovery")

    get "/api/v1/activities/#{activity.id}"

    assert_response :success
    assert_equal activity.id, response.parsed_body.dig("activity", "id")
  end

  test "returns not found for a missing activity" do
    get "/api/v1/activities/00000000-0000-0000-0000-000000000000"

    assert_response :not_found
    assert_equal "not_found", response.parsed_body.dig("errors", 0, "code")
  end

  test "Oura takes precedence without replacing a manual entry or changing legacy lists" do
    post "/api/v1/activities", params: activity_payload
    original = response.parsed_body.fetch("activity")
    payload = oura_payload
    post "/api/v1/activity_imports", params: payload
    assert_response :created
    imported = response.parsed_body.fetch("activity")
    assert_equal "oura", imported["source"]
    assert_equal 141, imported.dig("workout", "average_bpm")
    assert_equal original["id"], imported["manual_activity_id"]
    assert_equal original["notes"], imported["notes"]
    assert_equal original["focus_tags"], imported["focus_tags"]
    assert_equal "2026-10-07T18:03:00.000Z", imported["started_at"]

    assert_no_difference -> { Activity.count } do
      [ payload, oura_payload ].each do |replay|
        post "/api/v1/activity_imports", params: replay
        assert_response :ok
        assert_equal imported, response.parsed_body["activity"]
      end
    end
    get "/api/v1/activities", params: { include_imports: true }
    assert_equal [ imported ], response.parsed_body["activities"]
    get "/api/v1/activities"
    assert_equal [ original ], response.parsed_body["activities"]
  end

  test "late manual entries link once and separate games remain visible" do
    post "/api/v1/activity_imports", params: oura_payload
    post "/api/v1/activities", params: activity_payload
    assert_response :created
    second = oura_payload
    second[:activity_import][:workout].merge!(started_at: "2026-10-07T20:00:00Z", ended_at: "2026-10-07T21:00:00Z")
    post "/api/v1/activity_imports", params: second
    assert_response :created
    get "/api/v1/activities", params: { include_imports: true }
    assert_equal [ nil, "Pickup game" ], response.parsed_body["activities"].pluck("notes")
    assert_equal 2, response.parsed_body.dig("meta", "total")
  end

  test "Oura strength creates no workout or sets and leaves a separate game intact" do
    post "/api/v1/activities", params: activity_payload
    payload = oura_payload
    payload[:activity_import][:workout].merge!(workout_type: "Strength training", average_bpm: nil)
    assert_no_difference [ "WorkoutSession.count", "WorkoutSessionSet.count" ] do
      post "/api/v1/activity_imports", params: payload
      assert_response :created
    end
    get "/api/v1/activities", params: { include_imports: true }
    rows = response.parsed_body.fetch("activities")
    assert_equal %w[strength_training basketball], rows.pluck("kind")
    assert_equal "Strength training", rows.first.dig("workout", "workout_type")
    assert_nil rows.first.dig("workout", "average_bpm")
  end

  test "unlisted sports keep distinct kinds and never absorb an ambiguous manual entry" do
    manual = activity_payload
    manual[:activity][:kind] = "other"
    post "/api/v1/activities", params: manual
    assert_response :created
    [ "Underwater diving", "Trail skating" ].each do |name|
      payload = oura_payload
      payload[:activity_import][:workout][:workout_type] = name
      post "/api/v1/activity_imports", params: payload
      assert_response :created
      assert_equal name, response.parsed_body.dig("activity", "workout", "workout_type")
      assert_nil response.parsed_body.dig("activity", "manual_activity_id")
    end
    get "/api/v1/activities", params: { include_imports: true }
    assert_equal %w[other trail_skating underwater_diving], response.parsed_body["activities"].pluck("kind").sort
  end

  test "imports require an allowed source and cannot impersonate a rest day" do
    assert_no_difference -> { Activity.count } do
      [ nil, "manual", "unrecognized" ].each do |source|
        payload = oura_payload
        payload[:activity_import][:source] = source
        post "/api/v1/activity_imports", params: payload
        assert_response :unprocessable_content
      end
      payload = oura_payload
      payload[:activity_import][:workout][:workout_type] = "Rest day"
      post "/api/v1/activity_imports", params: payload
      assert_response :unprocessable_content
    end
  end

  test "invalid Oura imports are rejected" do
    [ { id: "bad" }, { duration_seconds: 0 }, { ended_at: nil }, { started_at: 123 } ].each do |invalid|
      payload = oura_payload
      payload[:activity_import][:workout].merge!(invalid)
      post "/api/v1/activity_imports", params: payload
      assert_response :unprocessable_content
    end
  end

  private

  def oura_payload
    workout = { id: SecureRandom.uuid, workout_type: "Basketball", started_at: "2026-10-07T18:03:00Z",
                ended_at: "2026-10-07T19:03:00Z", duration_seconds: 3600, average_bpm: 141 }
    { activity_import: { source: "oura", workout: } }
  end

  def create_activity(kind:, started_at: Time.zone.parse("2026-10-07 12:00:00"))
    Activity.create!(kind:, started_at:)
  end

  def activity_payload(id: nil)
    {
      activity: {
        id:,
        kind: "basketball",
        started_at: "2026-10-07T18:00:00Z",
        ended_at: "2026-10-07T19:12:00Z",
        notes: "Pickup game",
        focus_tags: [ "Lower Body", "Cardio" ]
      }.compact
    }
  end
end
