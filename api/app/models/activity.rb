class Activity < ApplicationRecord
  MANUAL_KINDS = %w[basketball rest_day recovery other].freeze
  IMPORT_SOURCES = %w[oura].freeze

  belongs_to :manual_activity, class_name: "Activity", optional: true

  # Keep the manual row for its notes, tags and original times. Older
  # clients understand only manual activity and never see the import.
  scope :manual, -> { where(source: "manual") }
  scope :imported, -> { where(source: IMPORT_SOURCES) }
  scope :combined, -> { where.not(id: imported.where.not(manual_activity_id: nil).select(:manual_activity_id)) }

  with_options if: :imported? do
    validates :kind, presence: true, exclusion: { in: %w[rest_day recovery] }
    validates :workout_type, presence: true, length: { maximum: 80 }
    validates :duration_seconds, numericality: { greater_than: 0 }
    validates :average_bpm, :active_kcal, :distance_m, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
    validate :valid_workout_interval
  end

  before_validation :normalize_fields

  validates :kind, inclusion: { in: MANUAL_KINDS }, unless: :imported?
  validates :source, inclusion: { in: [ "manual", *IMPORT_SOURCES ] }
  validates :started_at, presence: true
  validate :ended_at_follows_started_at

  def imported?
    IMPORT_SOURCES.include?(source)
  end

  def matchable?
    !%w[rest_day recovery other].include?(kind)
  end

  private

  def valid_workout_interval
    return if ended_at && started_at && ended_at > started_at

    errors.add(:ended_at, :invalid)
  end

  def normalize_fields
    self.source = source.to_s.strip.presence
    self.workout_type = workout_type.to_s.strip.presence
    self.kind = imported? ? workout_type&.parameterize(separator: "_") : kind.to_s.strip.presence
    self.notes = notes.to_s.strip.presence
    self.focus_tags = Array(focus_tags).map { |tag| tag.to_s.strip }.reject(&:blank?).uniq
  end

  def ended_at_follows_started_at
    return if ended_at.blank? || started_at.blank? || ended_at >= started_at

    errors.add(:ended_at, :invalid, message: "must be at or after the start time")
  end
end
