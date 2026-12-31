class Exercise < ApplicationRecord
  LOAD_TYPES = %w[
    lb
    kg
    machine_stack
    plate_count
    bodyweight
    bodyweight_plus_added
    assisted
    none
  ].freeze

  before_validation :normalize_fields
  before_update :preserve_target_units, if: :will_save_change_to_load_type?

  validates :name, presence: true
  validates :load_type, presence: true, inclusion: { in: LOAD_TYPES }
  validates :external_url, format: URI::DEFAULT_PARSER.make_regexp(%w[http https]), allow_blank: true

  private

  # Existing plans inherit the exercise unit until it changes. Remember the
  # original unit without rewriting prescriptions or historical sessions.
  def preserve_target_units
    # Copy only the persisted, database-checked unit. No targets change, so
    # option validation and target-edit callbacks are unnecessary.
    options = WorkoutTemplateExerciseOption.where(exercise: self, target_load_type: nil)
    options.update_all(target_load_type: load_type_in_database) # rubocop:disable Rails/SkipsModelValidations
  end

  def normalize_fields
    self.name = name.to_s.strip.presence
    self.primary_muscle_group = primary_muscle_group.to_s.strip
    self.load_type = load_type.to_s.strip.presence
    self.external_url = external_url.to_s.strip.presence
    self.secondary_muscle_groups = Array(secondary_muscle_groups).map { |group| group.to_s.strip }.reject(&:blank?)
  end
end
