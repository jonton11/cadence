class AddSetResultsToRoutineSessionItems < ActiveRecord::Migration[8.1]
  def change
    # NULL preserves historical checklist results without inferring reps.
    add_column :routine_session_items, :set_results, :jsonb
    add_check_constraint :routine_session_items, "jsonb_typeof(set_results) = 'object'",
                         name: "routine_session_item_set_results_object"
  end
end
