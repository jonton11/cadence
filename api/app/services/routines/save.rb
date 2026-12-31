module Routines
  class Save
    def self.call(...)
      new(...).call
    end

    def initialize(routine:, payload:, offline: false)
      @routine = routine
      @payload = payload
      @offline = offline
    end

    def call
      Routine.transaction do
        routine.assign_attributes(routine_attributes)
        # An item-only edit must also check and advance the parent's lock.
        routine.updated_at_will_change! if routine.persisted? && payload.key?(:items)
        routine.save!
        sync_items! if payload.key?(:items)
      end

      Routine.includes(items: :exercise).find(routine.id)
    end

    private

    attr_reader :routine, :payload

    def routine_attributes
      attributes = payload.slice(:name, :notes, :archived_at, :lock_version)
      attributes[:notes] ||= nil if @offline
      attributes
    end

    def sync_items!
      move_existing_items_out_of_range!
      seen_item_ids = []

      Array(payload[:items]).each_with_index do |item_payload, index|
        item = find_or_build_item(item_payload)
        item.assign_attributes(item_attributes(item_payload, index))
        item.save!
        seen_item_ids << item.id
      end

      routine.items.where.not(id: seen_item_ids).destroy_all
    end

    def move_existing_items_out_of_range!
      next_position = [ routine.items.maximum(:position).to_i, Array(payload[:items]).size ].max + 1

      routine.items.each do |item|
        item.update!(position: next_position)
        next_position += 1
      end
    end

    def find_or_build_item(item_payload)
      return routine.items.find_or_initialize_by(id: item_payload[:id]) if @offline
      return routine.items.build if item_payload[:id].blank?

      routine.items.find(item_payload[:id])
    end

    def item_attributes(item_payload, index)
      if @offline
        item_payload = { sets: nil, target_reps: nil, target_duration_seconds: nil, notes_override: nil }
          .merge(item_payload.to_h.symbolize_keys)
      end
      item_payload.slice(
        :exercise_id,
        :target_mode,
        :sets,
        :target_reps,
        :target_duration_seconds,
        :notes_override
      ).merge(position: index + 1)
    end
  end
end
