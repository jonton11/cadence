class WorkoutSession < ApplicationRecord
  STATUSES = %w[active completed canceled].freeze

  scope :from_templates, -> { where(routine_session_id: nil) }

  belongs_to :workout_template, optional: true
  belongs_to :routine_session, optional: true
  validates :workout_template, presence: true, unless: :routine_session_id
  validates :routine_session, presence: true, if: :routine_session_id
  validates :workout_template_id, absence: true, if: :routine_session_id
  has_many :exercises,
           -> { order(:position) },
           class_name: "WorkoutSessionExercise",
           dependent: :destroy,
           inverse_of: :workout_session

  before_validation :normalize_fields

  validates :workout_template_name, presence: true
  validates :status, inclusion: { in: STATUSES }
  validates :started_at, presence: true

  private

  def normalize_fields
    self.workout_template_name = workout_template_name.to_s.strip.presence
  end
end
