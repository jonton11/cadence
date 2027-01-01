module Api
  module V1
    class ActivitySerializer < ApplicationSerializer
      def as_json
        manual = record.source == "oura" ? record.manual_activity : nil
        result = {
          id: record.id,
          kind: record.kind,
          started_at: serialize_time(record.started_at),
          ended_at: serialize_time(record.ended_at),
          notes: manual&.notes || record.notes,
          focus_tags: manual&.focus_tags || record.focus_tags,
          source: record.source,
          created_at: serialize_time(record.created_at),
          updated_at: serialize_time(record.updated_at)
        }
        if record.source == "oura"
          result[:manual_activity_id] = record.manual_activity_id
          result[:oura] = result.slice(:id, :started_at, :ended_at).merge(
            record.slice(:workout_type, :duration_seconds, :average_bpm, :active_kcal, :distance_m)
          )
        end
        result
      end
    end
  end
end
