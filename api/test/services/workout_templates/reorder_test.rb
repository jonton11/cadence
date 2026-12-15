require "test_helper"

class WorkoutTemplates::ReorderTest < ActiveSupport::TestCase
  test "keeps existing versions for unchanged positions and rejects stale devices" do
    core = WorkoutTemplate.create!(name: "Core")
    upper = WorkoutTemplate.create!(name: "Upper")
    lower = WorkoutTemplate.create!(name: "Lower")
    original = [ upper, core, lower ].map { |item| item.slice(:id, :lock_version) }
    WorkoutTemplates::Reorder.call(original)
    assert_raises(WorkoutTemplates::Reorder::StaleOrder) do
      WorkoutTemplates::Reorder.call(original.reverse)
    end

    current = [ upper, lower, core ].map { |item| item.reload.slice(:id, :lock_version) }
    version = upper.lock_version
    WorkoutTemplates::Reorder.call(current)
    assert_equal version, upper.reload.lock_version
    assert_equal [ upper.id, lower.id, core.id ], WorkoutTemplate.order(:display_position).pluck(:id)
  end

  test "refuses archived workouts even when the list size is unchanged" do
    active = WorkoutTemplate.create!(name: "Active")
    archived = WorkoutTemplate.create!(name: "Archived", archived_at: Time.current)

    assert_raises(WorkoutTemplates::Reorder::StaleOrder) do
      WorkoutTemplates::Reorder.call([ archived.slice(:id, :lock_version) ])
    end
    assert_nil active.reload.display_position
    assert_nil archived.reload.display_position
  end
end
