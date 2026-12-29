class RoutineSessionItem < ApplicationRecord
  belongs_to :routine_session, inverse_of: :items
  belongs_to :routine_item, optional: true
  belongs_to :exercise, optional: true

  has_one :workout_session_exercise

  before_validation :normalize_fields

  validates :position, numericality: { only_integer: true, greater_than: 0 }, uniqueness: { scope: :routine_session_id }
  validates :exercise_name, presence: true
  validates :target_mode, inclusion: { in: RoutineItem::TARGET_MODES }
  validates :sets, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validates :target_reps, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validates :target_duration_seconds, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true

  # The offline API keeps its positional payload. Only workout rows store results.
  def set_results
    exercise = workout_session_exercise
    sets = exercise&.workout_session_sets
    return if sets.blank?

    sets.each_with_object({}) do |set, results|
      next if set.completion_state == "pending"

      result = { "unit" => exercise.selected_exercise_load_type }
      if set.completion_state == "not_performed"
        result["skipped"] = true
      else
        result["value"] = set.actual_seconds || set.actual_reps
        result["load"] = set.actual_load_value.to_f if set.actual_load_value
      end
      results[set.position.to_s] = result
    end
  end

  private

  def normalize_fields
    self.exercise_name = exercise_name.to_s.strip.presence
    self.notes = notes.to_s.strip.presence
  end
end
