require "test_helper"

class HealthMetricsApiTest < AuthenticatedApiTest
  test "filters sample payloads and deletion IDs from Rails request logs" do
    payload = health_metrics_payload.merge(deleted_health_metric_ids: [ SecureRandom.uuid ])
    post "/api/v1/health_metrics", params: payload
    assert_response :created
    assert_equal "[FILTERED]", request.filtered_parameters.fetch("health_metrics")
    assert_equal "[FILTERED]", request.filtered_parameters.fetch("deleted_health_metric_ids")
  end

  test "ingests an atomic batch of normalized health metrics" do
    assert_difference -> { HealthMetric.count }, 2 do
      post "/api/v1/health_metrics", params: health_metrics_payload
    end

    assert_response :created
    body = response.parsed_body
    assert_equal 2, body.fetch("health_metrics").size
    assert_equal({ "created" => 2, "replayed" => 0, "deleted" => 0 }, body.fetch("meta"))
    assert_equal "healthkit", body.dig("health_metrics", 0, "source")
    assert_equal 82.4, body.dig("health_metrics", 0, "value")
    assert_equal "2026-10-10T08:00:00.000Z", body.dig("health_metrics", 0, "started_at")
  end

  test "replays client identified metrics without duplication" do
    payload = health_metrics_payload

    post "/api/v1/health_metrics", params: payload
    assert_response :created
    original_metric = HealthMetric.find(payload[:health_metrics].first[:id])
    payload[:health_metrics].first[:value] = 75

    assert_no_difference -> { HealthMetric.count } do
      post "/api/v1/health_metrics", params: payload
    end

    assert_response :success
    assert_equal({ "created" => 0, "replayed" => 2, "deleted" => 0 }, response.parsed_body.fetch("meta"))
    assert_equal 82.4, original_metric.reload.value
  end

  test "requires client generated identifiers" do
    payload = health_metrics_payload
    payload[:health_metrics].first.delete(:id)

    assert_no_difference -> { HealthMetric.count } do
      post "/api/v1/health_metrics", params: payload
    end

    assert_response :unprocessable_content
    assert_equal "id", response.parsed_body.dig("errors", 0, "field")
  end

  test "rolls back the batch when a metric is invalid" do
    existing_metric = create_health_metric(
      kind: "steps",
      ended_at: Time.zone.parse("2026-10-09 09:00:00")
    )
    payload = health_metrics_payload
    payload[:health_metrics].last[:unit] = "miles"
    payload[:deleted_health_metric_ids] = [ existing_metric.id ]

    assert_no_difference -> { HealthMetric.count } do
      post "/api/v1/health_metrics", params: payload
    end

    assert_response :unprocessable_content
    assert_equal "unit", response.parsed_body.dig("errors", 0, "field")
    assert HealthMetric.exists?(existing_metric.id)
  end

  test "applies deletions idempotently for only the current user" do
    metric = create_health_metric(kind: "steps", ended_at: Time.zone.parse("2026-10-09 09:00:00"))
    other_user = User.create!(
      email_address: "health-owner@example.com",
      password: "password-long-enough",
      password_confirmation: "password-long-enough"
    )
    other_metric = create_health_metric(
      user: other_user,
      kind: "steps",
      ended_at: Time.zone.parse("2026-10-09 09:00:00")
    )

    post "/api/v1/health_metrics", params: {
      health_metrics: [],
      deleted_health_metric_ids: [ metric.id, other_metric.id, SecureRandom.uuid ]
    }, as: :json

    assert_response :success
    assert_equal [], response.parsed_body.fetch("health_metrics")
    assert_equal({ "created" => 0, "replayed" => 0, "deleted" => 1 }, response.parsed_body.fetch("meta"))
    assert_not HealthMetric.exists?(metric.id)
    assert HealthMetric.exists?(other_metric.id)
  end

  test "limits scoped deletions to matching records starting inside the import window" do
    start = Time.utc(2026, 11, 16, 7)
    prior = create_health_metric(kind: "steps", ended_at: start + 30.minutes)
    current = create_health_metric(kind: "steps", ended_at: start + 1.hour)
    unrelated = create_health_metric(kind: "active_energy", unit: "kcal", ended_at: start + 1.hour)
    payload = {
      kind: "steps", import_start: start.iso8601,
      deleted_health_metric_ids: [ prior.id, current.id, unrelated.id, SecureRandom.uuid ]
    }

    [ 1, 0 ].each do |expected|
      post "/api/v1/health_metrics/changes", params: payload
      assert_response :ok
      assert_equal expected, response.parsed_body.dig("meta", "deleted")
    end
    assert HealthMetric.exists?(prior.id)
    assert HealthMetric.exists?(unrelated.id)
    assert_not HealthMetric.exists?(current.id)
  end

  test "rejects missing or invalid bounds and mismatched samples before deleting" do
    record = create_health_metric(kind: "steps", ended_at: Time.utc(2026, 12, 15))
    base = { kind: "steps", deleted_health_metric_ids: [ record.id ] }
    post "/api/v1/health_metrics/changes", params: base
    assert_response :unprocessable_content
    assert HealthMetric.exists?(record.id)

    [ nil, "invalid", "2026-11-16T07:00:00", "2026-11-16T07:00:00Z" ].each do |start|
      post "/api/v1/health_metrics/changes", params: base.merge(import_start: start, health_metrics: [ health_metric_payload ])
      assert_response :unprocessable_content
      assert HealthMetric.exists?(record.id)
    end
    post "/api/v1/health_metrics/changes", params: base.merge(kind: "body_weight", health_metrics: [ health_metric_payload ])
    assert_response :unprocessable_content
    assert HealthMetric.exists?(record.id)
  end

  test "saves new samples alongside removals and ignores duplicate samples on retry" do
    current = create_health_metric(kind: "steps", ended_at: Time.utc(2026, 12, 15))
    changes = {
      kind: "steps", import_start: "2026-10-10T08:00:00.000Z",
      health_metrics: [ health_metric_payload ], deleted_health_metric_ids: [ current.id ]
    }
    post "/api/v1/health_metrics/changes", params: changes
    assert_response :created
    assert_equal({ "created" => 1, "replayed" => 0, "deleted" => 1 }, response.parsed_body.fetch("meta"))
    assert_equal "[FILTERED]", request.filtered_parameters.fetch("health_metrics")
    assert_equal "[FILTERED]", request.filtered_parameters.fetch("deleted_health_metric_ids")

    post "/api/v1/health_metrics/changes", params: changes
    assert_response :ok
    assert_equal({ "created" => 0, "replayed" => 1, "deleted" => 0 }, response.parsed_body.fetch("meta"))
  end

  test "accepts weight changes without a start date" do
    post "/api/v1/health_metrics/changes", params: { kind: "body_weight", health_metrics: [ health_metrics_payload[:health_metrics].first ] }
    assert_response :created
    assert_equal 1, response.parsed_body.dig("meta", "created")
  end

  test "ignores a client supplied source" do
    payload = health_metrics_payload
    payload[:health_metrics].first[:source] = "oura"

    post "/api/v1/health_metrics", params: payload

    assert_response :created
    assert_equal "healthkit", response.parsed_body.dig("health_metrics", 0, "source")
  end

  test "rejects invalid timestamps before ingestion" do
    payload = health_metrics_payload
    payload[:health_metrics].first[:started_at] = "this morning"

    post "/api/v1/health_metrics", params: payload

    assert_response :unprocessable_content
    error = response.parsed_body.fetch("errors").first
    assert_equal "health_metrics[0].started_at", error.fetch("field")
    assert_equal "invalid", error.fetch("code")
  end

  test "rejects empty and oversized batches" do
    post "/api/v1/health_metrics", params: { health_metrics: [] }

    assert_response :unprocessable_content
    assert_equal "health_metrics", response.parsed_body.dig("errors", 0, "field")

    post "/api/v1/health_metrics", params: {
      health_metrics: Array.new(Api::V1::HealthMetricsController::MAX_BATCH_SIZE + 1) { health_metric_payload }
    }

    assert_response :unprocessable_content
  end

  test "lists only the current user's metrics with filters and pagination" do
    other_user = User.create!(
      email_address: "other@example.com",
      password: "password-long-enough",
      password_confirmation: "password-long-enough"
    )
    create_health_metric(kind: "steps", ended_at: Time.zone.parse("2026-10-09 09:00:00"))
    newest = create_health_metric(kind: "steps", ended_at: Time.zone.parse("2026-10-10 09:00:00"))
    create_health_metric(user: other_user, kind: "steps", ended_at: Time.zone.parse("2026-10-11 09:00:00"))
    create_health_metric(kind: "body_weight", unit: "kg", ended_at: Time.zone.parse("2026-10-12 09:00:00"))

    get "/api/v1/health_metrics", params: { kind: "steps", limit: 1 }

    assert_response :success
    body = response.parsed_body
    assert_equal [ newest.id ], body.fetch("health_metrics").pluck("id")
    assert_equal({ "limit" => 1, "offset" => 0, "total" => 2 }, body.fetch("meta"))
  end

  test "daily steps cover all pages in local time and distinguish zero from missing" do
    travel_to Time.utc(2026, 3, 9, 2) do
      midnight = Time.utc(2026, 3, 8, 8)
      9.times { create_health_metric(kind: "steps", ended_at: midnight + 1.hour) }
      create_health_metric(kind: "steps", ended_at: midnight)
      create_health_metric(kind: "steps", ended_at: midnight + 23.hours)
      create_health_metric(kind: "steps", ended_at: midnight - 48.hours).update!(value: 0)
      create_health_metric(kind: "active_energy", unit: "kcal", ended_at: midnight + 1.hour)
      get "/api/v1/health_metrics/daily", params: { kind: "steps", time_zone: "America/Vancouver" }
      assert_response :ok
      rows = response.parsed_body.fetch("days")
      assert_equal 7, rows.size
      assert_equal({ "date" => "2026-03-08", "value" => 9 }, rows.first)
      assert_equal [ 9, 1, nil, 0, nil, nil, nil ], rows.pluck("value")
    end
  end

  test "daily energy is scoped to the user and preserves fractional samples" do
    other = User.create!(email_address: "other@example.com", password: "password-long-enough")
    travel_to Time.utc(2026, 12, 15, 14) do
      2.times do
        create_health_metric(kind: "active_energy", unit: "kcal", ended_at: Time.current).update!(value: 0.6)
      end
      create_health_metric(user: other, kind: "active_energy", unit: "kcal", ended_at: Time.current)
      get "/api/v1/health_metrics/daily", params: { kind: "active_energy", time_zone: "UTC" }
      assert_response :ok
      assert_equal 1.2, response.parsed_body.dig("days", 0, "value")
    end
  end

  test "nightly sleep merges overlap and clips at local evening and noon across a clock change" do
    travel_to Time.utc(2026, 3, 8, 22) do
      first = Time.utc(2026, 3, 8, 2)
      [ [ -1, 1 ], [ 4, 10 ], [ 5, 6 ], [ 8, 12 ], [ 16, 18 ], [ 19, 20 ] ].each do |left, right|
        create_health_metric(kind: "sleep_duration", unit: "minutes", ended_at: first + right.hours)
          .update!(started_at: first + left.hours)
      end
      get "/api/v1/health_metrics/daily", params: { kind: "sleep_duration", time_zone: "America/Vancouver" }
      assert_response :ok
      assert_equal 600, response.parsed_body.dig("days", 0, "value")
      assert_nil response.parsed_body.dig("days", 1, "value")
    end
  end

  test "daily totals reject invalid zones and unsupported kinds" do
    get "/api/v1/health_metrics/daily", params: { kind: "steps", time_zone: "Unknown" }
    assert_response :unprocessable_content
    get "/api/v1/health_metrics/daily", params: { kind: "body_weight", time_zone: "UTC" }
    assert_response :unprocessable_content
  end

  test "nutrition totals include distinct same-time samples and the last daily body measurements" do
    travel_to Time.utc(2026, 3, 9, 2) do
      start = Time.utc(2026, 3, 8, 8)
      other = User.create!(email_address: "nutrition@example.com", password: "password-long-enough")
      create_health_metric(user: other, kind: "protein", unit: "g", ended_at: start + 1.hour)
      create_health_metric(kind: "active_energy", unit: "kcal", ended_at: start + 1.hour)
      create_health_metric(kind: "body_weight", unit: "kg", ended_at: start + 1.hour)
      create_health_metric(kind: "body_weight", unit: "kg", ended_at: start + 2.hours).update!(value: 78.2)
      create_health_metric(kind: "body_fat_percentage", unit: "percent", ended_at: start + 1.hour).update!(value: 18)
      create_health_metric(kind: "protein", unit: "g", ended_at: start).update!(value: 0)
      # A future meal today, tomorrow at midnight and a future weigh-in on a 23-hour day.
      create_health_metric(kind: "protein", unit: "g", ended_at: start + 22.hours)
      create_health_metric(kind: "protein", unit: "g", ended_at: start + 23.hours).update!(started_at: start + 23.hours)
      create_health_metric(kind: "body_weight", unit: "kg", ended_at: start + 22.hours)
      create_health_metric(kind: "total_fat", unit: "g", ended_at: start - 31.days)

      %w[dietary_energy protein carbohydrates total_fat].zip([ 525, 31.25, 56, 18 ]).each do |kind, value|
        unit = kind == "dietary_energy" ? "kcal" : "g"
        create_health_metric(kind:, unit:, ended_at: start + 1.hour).update!(value:)
      end
      create_health_metric(kind: "protein", unit: "g", ended_at: start + 1.hour).update!(value: 31.25)
      get "/api/v1/health_metrics/nutrition", params: { time_zone: "America/Vancouver" }
      assert_response :ok
      days = response.parsed_body.fetch("days")
      assert_equal 30, days.size
      assert_equal "2026-02-07", days.last.fetch("date")
      assert_equal({ "date" => "2026-03-08", "dietary_energy" => 525, "protein" => 63.5,
                     "carbohydrates" => 56, "total_fat" => 18, "body_weight" => 78.2,
                     "body_fat_percentage" => 18 }, days.first)
      assert_equal 0, days.second.fetch("protein")
      assert_nil days.third.fetch("protein")
      assert_nil days.last.fetch("total_fat")
    end
  end

  test "scoped nutrition changes replay and replace a corrected sample" do
    sample = health_metric_payload(kind: "protein", unit: "g", value: 12.5)
    changes = { kind: "protein", import_start: "2026-10-01T00:00:00Z", health_metrics: [ sample ] }
    2.times { post "/api/v1/health_metrics/changes", params: changes }
    assert_response :ok
    assert_equal 1, response.parsed_body.dig("meta", "replayed")
    replacement = sample.merge(id: SecureRandom.uuid, value: 13.2)
    post "/api/v1/health_metrics/changes", params: changes.merge(
      health_metrics: [ replacement ], deleted_health_metric_ids: [ sample.fetch(:id) ]
    )
    assert_response :created
    assert_equal [ 13.2 ], users(:primary).health_metrics.where(kind: "protein").pluck(:value).map(&:to_f)
    post "/api/v1/health_metrics/changes", params: changes.merge(health_metrics: [ sample.merge(unit: "kcal") ])
    assert_response :unprocessable_content
    get "/api/v1/health_metrics/nutrition", params: { time_zone: "Invalid" }
    assert_response :unprocessable_content
  end

  private

  def health_metrics_payload
    {
      health_metrics: [
        health_metric_payload(
          kind: "body_weight",
          value: 82.4,
          unit: "kg",
          started_at: "2026-10-10T08:00:00Z",
          ended_at: "2026-10-10T08:00:00Z"
        ),
        health_metric_payload
      ]
    }
  end

  def health_metric_payload(**attributes)
    {
      id: SecureRandom.uuid,
      kind: "steps",
      value: 1_250,
      unit: "count",
      started_at: "2026-10-10T08:00:00Z",
      ended_at: "2026-10-10T09:00:00Z"
    }.merge(attributes)
  end

  def create_health_metric(
    user: users(:primary),
    kind:,
    unit: "count",
    ended_at:
  )
    HealthMetric.create!(
      id: SecureRandom.uuid,
      user:,
      kind:,
      value: 1,
      unit:,
      started_at: ended_at - 1.hour,
      ended_at:
    )
  end
end
