module RoutineSessionItems
  class Update
    def self.call(...)
      new(...).call
    end

    def initialize(routine_session_item:, attributes:, completed_at: Time.current)
      @routine_session_item = routine_session_item
      @attributes = attributes.to_h.symbolize_keys
      @completed_at = completed_at
    end

    def call
      routine_session_item.routine_session.with_lock do
        ensure_session_is_active!
        routine_session_item.reload
        if attributes.key?(:set_results)
          unless attributes[:lock_version].present?
            routine_session_item.errors.add(:lock_version, :blank)
            raise ActiveRecord::RecordInvalid, routine_session_item
          end
          # Partial set edits also need to advance the item version for offline replay.
          routine_session_item.updated_at_will_change!
          routine_session_item.updated_at = Time.current
        elsif routine_session_item.set_results.present?
          routine_session_item.errors.add(:set_results, "cannot replace logged sets with a checklist")
          raise ActiveRecord::RecordInvalid, routine_session_item
        end
        routine_session_item.update!(update_attributes)
        if attributes.key?(:set_results)
          RecordSets.new(routine_session_item, attributes[:set_results], recorded_at: completed_at).call
        end
        routine_session_item.workout_session_exercise&.update!(status: completed? ? "completed" : "pending")
      end
      routine_session_item.reload
    end

    private

    attr_reader :routine_session_item, :attributes, :completed_at

    def ensure_session_is_active!
      return if routine_session_item.routine_session.status == "active"

      routine_session_item.errors.add(:base, "Completed routine history cannot be changed")
      raise ActiveRecord::RecordInvalid, routine_session_item
    end

    def update_attributes
      attributes.slice(:lock_version).merge(
        completed_at: completed? ? attributes.fetch(:completed_at, completed_at) || completed_at : nil
      )
    end

    def completed?
      ActiveModel::Type::Boolean.new.cast(attributes.fetch(:completed))
    end
  end
end
