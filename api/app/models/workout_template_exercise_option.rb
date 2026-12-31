class WorkoutTemplateExerciseOption < ApplicationRecord
  belongs_to :workout_template_slot, inverse_of: :exercise_options
  belongs_to :exercise
  has_many :workout_session_exercises, dependent: :nullify, inverse_of: :workout_template_exercise_option

  validates :position, numericality: { only_integer: true, greater_than: 0 }
  validates :exercise_id, uniqueness: { scope: :workout_template_slot_id }
  validates :starting_load_value, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
  validates :next_load_value, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
  validates :calculated_next_load_value, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
  validates :progression_increment, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
  validate :default_option_matches_slot_default
  before_update :adopt_current_unit, if: :target_changed?

  def targets_match?
    target_load_type.nil? || target_load_type == exercise.load_type
  end

  def planned_working_load_value(completed_history: nil)
    return unless targets_match?

    completed_history = completed_history? if completed_history.nil?
    return starting_load_value unless completed_history

    next_load_value || calculated_next_load_value || starting_load_value
  end

  private

  def target_changed?
    will_save_change_to_exercise_id? || will_save_change_to_starting_load_value? || will_save_change_to_next_load_value?
  end

  def adopt_current_unit
    return if target_load_type.nil? || targets_match?

    # Only a deliberately entered target can replace the previous unit's plan.
    return unless will_save_change_to_exercise_id? ||
                  (will_save_change_to_starting_load_value? && starting_load_value) ||
                  (will_save_change_to_next_load_value? && next_load_value)

    self.next_load_value = nil unless will_save_change_to_next_load_value?
    self.starting_load_value = nil unless will_save_change_to_starting_load_value?
    self.progression_increment = nil unless will_save_change_to_progression_increment?
    self.target_load_type = nil
    self.calculated_next_load_value = nil
  end

  def completed_history?
    if workout_session_exercises.loaded?
      return workout_session_exercises.any? { |session_exercise| session_exercise.workout_session.status == "completed" }
    end

    workout_session_exercises.joins(:workout_session).where(workout_sessions: { status: "completed" }).exists?
  end

  def default_option_matches_slot_default
    return unless is_default?
    return if workout_template_slot.blank?
    return if exercise_id == workout_template_slot.default_exercise_id

    errors.add(:exercise_id, "must match the slot default exercise")
  end
end
