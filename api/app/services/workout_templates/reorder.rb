module WorkoutTemplates
  class Reorder
    class InvalidOrder < StandardError; end
    class StaleOrder < StandardError; end

    def self.call(entries)
      ids = entries.map { |entry| entry[:id] }
      raise InvalidOrder unless ids.size.between?(1, 100) && ids.uniq.size == ids.size
      raise InvalidOrder unless entries.all? { |entry| entry[:id].is_a?(String) && entry[:lock_version].is_a?(Integer) }

      WorkoutTemplate.transaction do
        # Lock in a consistent order and detect a missing or newly added workout.
        active = WorkoutTemplate.where(archived_at: nil).order(:id).limit(ids.size + 1).lock.index_by(&:id)
        raise StaleOrder unless active.keys.sort == ids.sort

        entries.each_with_index do |entry, index|
          template = active.fetch(entry[:id])
          raise StaleOrder unless entry[:lock_version] == template.lock_version

          template.update!(display_position: index + 1)
        end
      end
    end
  end
end
