module HealthMetrics
  class Ingest
    Result = Struct.new(:health_metrics, :created_count, :deleted_count, keyword_init: true)

    def self.call(...)
      new(...).call
    end

    def initialize(user:, records:, deleted_ids: [])
      @user = user
      @records = records
      @deleted_ids = deleted_ids
    end

    def call
      HealthMetric.transaction do
        deleted_count = user.health_metrics.where(id: deleted_ids).delete_all
        created_count = insert_new_records
        Result.new(health_metrics: records_in_input_order, created_count:, deleted_count:)
      end
    end

    private

    attr_reader :user, :records, :deleted_ids

    def insert_new_records
      now = Time.current
      rows = new_records.map { |metric| insert_row(metric, now) }
      return 0 if rows.empty?

      HealthMetric.insert_all(rows, unique_by: :id, returning: [ :id ]).rows.size
    end

    def new_records
      seen_ids = existing_ids
      records.filter_map do |attributes|
        id = attributes[:id].to_s
        next if id.present? && seen_ids.include?(id)

        metric = user.health_metrics.build(attributes.except(:id).merge(id: attributes[:id], source: "healthkit"))
        metric.validate!
        seen_ids.add(id) if id.present?
        metric
      end
    end

    def existing_ids
      user.health_metrics.where(id: records.filter_map { |attributes| attributes[:id] }).pluck(:id).to_set(&:to_s)
    end

    def records_in_input_order
      loaded = user.health_metrics.where(id: records.filter_map { |attributes| attributes[:id] }).index_by { |metric| metric.id.to_s }
      records.map { |attributes| loaded.fetch(attributes[:id].to_s) }
    end

    def insert_row(metric, now)
      {
        "id" => metric.id,
        "user_id" => metric.user_id,
        "kind" => metric.kind,
        "value" => metric.value,
        "unit" => metric.unit,
        "started_at" => metric.started_at,
        "ended_at" => metric.ended_at,
        "source" => metric.source,
        "created_at" => now,
        "updated_at" => now
      }
    end
  end
end
