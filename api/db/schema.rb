# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_31_000000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"
  enable_extension "pgcrypto"

  create_table "activities", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "kind", null: false
    t.datetime "started_at", null: false
    t.datetime "ended_at"
    t.text "notes"
    t.string "focus_tags", default: [], null: false, array: true
    t.string "source", default: "manual", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "manual_activity_id"
    t.string "workout_type"
    t.float "duration_seconds"
    t.float "average_bpm"
    t.float "active_kcal"
    t.float "distance_m"
    t.index ["kind"], name: "index_activities_on_kind"
    t.index ["manual_activity_id"], name: "index_activities_on_manual_activity_id", unique: true
    t.index ["started_at"], name: "index_activities_on_started_at"
    t.check_constraint "ended_at IS NULL OR ended_at >= started_at", name: "activities_end_after_start"
    t.check_constraint "source::text = 'manual'::text AND (kind::text = ANY (ARRAY['basketball'::character varying, 'rest_day'::character varying, 'recovery'::character varying, 'other'::character varying]::text[])) OR source::text <> 'manual'::text AND kind::text <> ''::text AND (kind::text <> ALL (ARRAY['rest_day'::character varying, 'recovery'::character varying]::text[]))", name: "activities_kind_valid"
    t.check_constraint "source::text = 'manual'::text AND workout_type IS NULL AND manual_activity_id IS NULL OR source::text = 'oura'::text AND workout_type IS NOT NULL AND ended_at IS NOT NULL AND ended_at > started_at AND duration_seconds IS NOT NULL AND duration_seconds > 0::double precision AND (manual_activity_id IS NULL OR manual_activity_id <> id)", name: "activities_source_valid"
  end

  create_table "api_tokens", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id", null: false
    t.string "name", null: false
    t.string "token_digest", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["token_digest"], name: "index_api_tokens_on_token_digest", unique: true
    t.index ["user_id", "name"], name: "index_api_tokens_on_user_id_and_name", unique: true
    t.index ["user_id"], name: "index_api_tokens_on_user_id"
  end

  create_table "exercises", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.string "primary_muscle_group", null: false
    t.string "secondary_muscle_groups", default: [], null: false, array: true
    t.string "load_type", null: false
    t.text "notes"
    t.string "external_url"
    t.datetime "archived_at"
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["archived_at"], name: "index_exercises_on_archived_at"
    t.check_constraint "load_type::text = ANY (ARRAY['lb'::character varying, 'kg'::character varying, 'machine_stack'::character varying, 'plate_count'::character varying, 'bodyweight'::character varying, 'bodyweight_plus_added'::character varying, 'assisted'::character varying, 'none'::character varying]::text[])", name: "exercises_load_type_valid"
    t.check_constraint "name::text <> ''::text", name: "exercises_name_present"
  end

  create_table "health_metrics", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id", null: false
    t.string "kind", null: false
    t.decimal "value", precision: 14, scale: 4, null: false
    t.string "unit", null: false
    t.datetime "started_at", null: false
    t.datetime "ended_at", null: false
    t.string "source", default: "healthkit", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "ended_at"], name: "index_health_metrics_on_user_id_and_ended_at"
    t.index ["user_id", "kind", "ended_at"], name: "index_health_metrics_on_user_id_and_kind_and_ended_at"
    t.check_constraint "ended_at >= started_at", name: "health_metrics_end_after_start"
    t.check_constraint "kind::text = 'body_weight'::text AND unit::text = 'kg'::text OR kind::text = 'body_fat_percentage'::text AND unit::text = 'percent'::text OR kind::text = 'steps'::text AND unit::text = 'count'::text OR kind::text = 'active_energy'::text AND unit::text = 'kcal'::text OR kind::text = 'sleep_duration'::text AND unit::text = 'minutes'::text OR kind::text = 'resting_heart_rate'::text AND unit::text = 'bpm'::text OR kind::text = 'dietary_energy'::text AND unit::text = 'kcal'::text OR kind::text = 'protein'::text AND unit::text = 'g'::text OR kind::text = 'carbohydrates'::text AND unit::text = 'g'::text OR kind::text = 'total_fat'::text AND unit::text = 'g'::text", name: "health_metrics_kind_unit_valid"
    t.check_constraint "kind::text = ANY (ARRAY['body_weight'::character varying, 'body_fat_percentage'::character varying, 'steps'::character varying, 'active_energy'::character varying, 'sleep_duration'::character varying, 'resting_heart_rate'::character varying, 'dietary_energy'::character varying, 'protein'::character varying, 'carbohydrates'::character varying, 'total_fat'::character varying]::text[])", name: "health_metrics_kind_valid"
    t.check_constraint "source::text = 'healthkit'::text", name: "health_metrics_source_valid"
    t.check_constraint "value >= 0::numeric", name: "health_metrics_value_nonnegative"
  end

  create_table "routine_items", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "routine_id", null: false
    t.uuid "exercise_id", null: false
    t.integer "position", null: false
    t.string "target_mode", null: false
    t.integer "sets"
    t.integer "target_reps"
    t.integer "target_duration_seconds"
    t.text "notes_override"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["exercise_id"], name: "index_routine_items_on_exercise_id"
    t.index ["routine_id", "position"], name: "index_routine_items_on_routine_id_and_position", unique: true
    t.index ["routine_id"], name: "index_routine_items_on_routine_id"
    t.check_constraint "\"position\" > 0", name: "routine_items_position_positive"
    t.check_constraint "sets IS NULL OR sets > 0", name: "routine_items_sets_positive"
    t.check_constraint "target_duration_seconds IS NULL OR target_duration_seconds > 0", name: "routine_items_target_duration_positive"
    t.check_constraint "target_mode::text = ANY (ARRAY['completion_only'::character varying, 'reps'::character varying, 'duration'::character varying, 'load_optional'::character varying]::text[])", name: "routine_items_target_mode_valid"
    t.check_constraint "target_reps IS NULL OR target_reps > 0", name: "routine_items_target_reps_positive"
  end

  create_table "routine_session_items", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "routine_session_id", null: false
    t.uuid "routine_item_id"
    t.uuid "exercise_id"
    t.integer "position", null: false
    t.string "exercise_name", null: false
    t.string "target_mode", null: false
    t.integer "sets"
    t.integer "target_reps"
    t.integer "target_duration_seconds"
    t.text "notes"
    t.datetime "completed_at"
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["exercise_id"], name: "index_routine_session_items_on_exercise_id"
    t.index ["routine_item_id"], name: "index_routine_session_items_on_routine_item_id"
    t.index ["routine_session_id", "position"], name: "index_routine_session_items_on_routine_session_id_and_position", unique: true
    t.index ["routine_session_id"], name: "index_routine_session_items_on_routine_session_id"
    t.check_constraint "\"position\" > 0", name: "routine_session_items_position_positive"
    t.check_constraint "exercise_name::text <> ''::text", name: "routine_session_items_exercise_name_present"
    t.check_constraint "sets IS NULL OR sets > 0", name: "routine_session_items_sets_positive"
    t.check_constraint "target_duration_seconds IS NULL OR target_duration_seconds > 0", name: "routine_session_items_target_duration_positive"
    t.check_constraint "target_mode::text = ANY (ARRAY['completion_only'::character varying, 'reps'::character varying, 'duration'::character varying, 'load_optional'::character varying]::text[])", name: "routine_session_items_target_mode_valid"
    t.check_constraint "target_reps IS NULL OR target_reps > 0", name: "routine_session_items_target_reps_positive"
  end

  create_table "routine_sessions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "routine_id"
    t.string "routine_name", null: false
    t.string "status", default: "active", null: false
    t.datetime "started_at", null: false
    t.datetime "completed_at"
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["routine_id"], name: "index_routine_sessions_on_routine_id"
    t.index ["started_at"], name: "index_routine_sessions_on_started_at"
    t.index ["status"], name: "index_routine_sessions_on_status"
    t.check_constraint "routine_name::text <> ''::text", name: "routine_sessions_name_present"
    t.check_constraint "status::text = 'active'::text AND completed_at IS NULL OR status::text = 'completed'::text AND completed_at IS NOT NULL", name: "routine_sessions_completion_matches_status"
    t.check_constraint "status::text = ANY (ARRAY['active'::character varying, 'completed'::character varying]::text[])", name: "routine_sessions_status_valid"
  end

  create_table "routines", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.text "notes"
    t.datetime "archived_at"
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["archived_at"], name: "index_routines_on_archived_at"
    t.check_constraint "name::text <> ''::text", name: "routines_name_present"
  end

  create_table "sessions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id", null: false
    t.string "ip_address"
    t.string "user_agent"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_sessions_on_user_id"
  end

  create_table "users", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "email_address", null: false
    t.string "password_digest", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["email_address"], name: "index_users_on_email_address", unique: true
  end

  create_table "workout_session_exercises", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "workout_session_id", null: false
    t.uuid "workout_template_slot_id"
    t.uuid "workout_template_exercise_option_id"
    t.uuid "selected_exercise_id", null: false
    t.integer "position", null: false
    t.string "label", null: false
    t.string "selected_exercise_name", null: false
    t.string "selected_exercise_load_type", null: false
    t.integer "rest_seconds", default: 180, null: false
    t.decimal "planned_working_load_value", precision: 10, scale: 2
    t.decimal "progression_increment", precision: 10, scale: 2
    t.string "status", default: "pending", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "lock_version", default: 0, null: false
    t.uuid "routine_session_item_id"
    t.index ["routine_session_item_id"], name: "index_workout_session_exercises_on_routine_session_item_id", unique: true
    t.index ["selected_exercise_id"], name: "index_workout_session_exercises_on_selected_exercise_id"
    t.index ["workout_session_id", "position"], name: "index_session_exercises_on_session_and_position"
    t.index ["workout_session_id"], name: "index_workout_session_exercises_on_workout_session_id"
    t.index ["workout_template_exercise_option_id"], name: "idx_on_workout_template_exercise_option_id_8af7b4a1e9"
    t.index ["workout_template_slot_id"], name: "index_workout_session_exercises_on_workout_template_slot_id"
    t.check_constraint "\"position\" > 0", name: "workout_session_exercises_position_positive"
    t.check_constraint "label::text <> ''::text", name: "workout_session_exercises_label_present"
    t.check_constraint "planned_working_load_value IS NULL OR planned_working_load_value >= 0::numeric", name: "workout_session_exercises_planned_load_non_negative"
    t.check_constraint "progression_increment IS NULL OR progression_increment >= 0::numeric", name: "workout_session_exercises_increment_non_negative"
    t.check_constraint "rest_seconds >= 0", name: "workout_session_exercises_rest_seconds_non_negative"
    t.check_constraint "selected_exercise_load_type::text = ANY (ARRAY['lb'::character varying, 'kg'::character varying, 'machine_stack'::character varying, 'plate_count'::character varying, 'bodyweight'::character varying, 'bodyweight_plus_added'::character varying, 'assisted'::character varying, 'none'::character varying]::text[])", name: "workout_session_exercises_load_type_valid"
    t.check_constraint "selected_exercise_name::text <> ''::text", name: "workout_session_exercises_selected_name_present"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying, 'completed'::character varying, 'skipped'::character varying]::text[])", name: "workout_session_exercises_status_valid"
  end

  create_table "workout_session_sets", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "workout_session_exercise_id", null: false
    t.uuid "workout_template_set_prescription_id"
    t.integer "position", null: false
    t.string "set_type", null: false
    t.integer "target_rep_min"
    t.integer "target_rep_max"
    t.string "load_strategy", null: false
    t.decimal "prescribed_load_value", precision: 10, scale: 2
    t.decimal "planned_load_value", precision: 10, scale: 2
    t.integer "actual_reps"
    t.decimal "actual_load_value", precision: 10, scale: 2
    t.string "completion_state", default: "pending", null: false
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "lock_version", default: 0, null: false
    t.string "measurement", default: "reps", null: false
    t.integer "target_seconds"
    t.integer "actual_seconds"
    t.index ["workout_session_exercise_id", "position"], name: "index_session_sets_on_exercise_and_position"
    t.index ["workout_session_exercise_id"], name: "index_workout_session_sets_on_workout_session_exercise_id"
    t.index ["workout_template_set_prescription_id"], name: "idx_on_workout_template_set_prescription_id_7c1a64c39d"
    t.check_constraint "(completion_state::text = ANY (ARRAY['completed'::character varying, 'attempted_but_target_not_met'::character varying]::text[])) AND completed_at IS NOT NULL AND num_nonnulls(actual_reps, actual_seconds) = 1 OR (completion_state::text = ANY (ARRAY['pending'::character varying, 'not_performed'::character varying]::text[])) AND actual_reps IS NULL AND actual_load_value IS NULL AND completed_at IS NULL AND actual_seconds IS NULL", name: "workout_session_sets_actuals_match_completion_state"
    t.check_constraint "\"position\" > 0", name: "workout_session_sets_position_positive"
    t.check_constraint "actual_load_value IS NULL OR actual_load_value >= 0::numeric", name: "workout_session_sets_actual_load_non_negative"
    t.check_constraint "actual_reps IS NULL OR actual_reps >= 0", name: "workout_session_sets_actual_reps_non_negative"
    t.check_constraint "completion_state::text = ANY (ARRAY['pending'::character varying, 'completed'::character varying, 'attempted_but_target_not_met'::character varying, 'not_performed'::character varying]::text[])", name: "workout_session_sets_completion_state_valid"
    t.check_constraint "load_strategy::text = ANY (ARRAY['working_load'::character varying, 'percentage_of_working_load'::character varying, 'explicit'::character varying, 'bodyweight'::character varying, 'none'::character varying]::text[])", name: "workout_session_sets_load_strategy_valid"
    t.check_constraint "measurement::text = 'reps'::text AND target_rep_min IS NOT NULL AND target_rep_max IS NOT NULL AND target_seconds IS NULL AND actual_seconds IS NULL OR measurement::text = 'open_reps'::text AND target_rep_min IS NULL AND target_rep_max IS NULL AND target_seconds IS NULL AND actual_seconds IS NULL OR measurement::text = 'seconds'::text AND target_rep_min IS NULL AND target_rep_max IS NULL AND actual_reps IS NULL AND (target_seconds IS NULL OR target_seconds > 0) AND (actual_seconds IS NULL OR actual_seconds >= 0)", name: "workout_set_measurement"
    t.check_constraint "planned_load_value IS NULL OR planned_load_value >= 0::numeric", name: "workout_session_sets_planned_load_non_negative"
    t.check_constraint "prescribed_load_value IS NULL OR prescribed_load_value >= 0::numeric", name: "workout_session_sets_prescribed_load_non_negative"
    t.check_constraint "set_type::text = ANY (ARRAY['warmup'::character varying, 'working'::character varying]::text[])", name: "workout_session_sets_type_valid"
    t.check_constraint "target_rep_max >= target_rep_min", name: "workout_session_sets_rep_range_valid"
    t.check_constraint "target_rep_min > 0", name: "workout_session_sets_rep_min_positive"
  end

  create_table "workout_sessions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "workout_template_id"
    t.string "workout_template_name", null: false
    t.string "status", default: "active", null: false
    t.datetime "started_at", null: false
    t.datetime "completed_at"
    t.datetime "canceled_at"
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "routine_session_id"
    t.index ["routine_session_id"], name: "index_workout_sessions_on_routine_session_id", unique: true
    t.index ["started_at"], name: "index_workout_sessions_on_started_at"
    t.index ["status", "completed_at"], name: "index_workout_sessions_on_status_and_completed_at"
    t.index ["status"], name: "index_workout_sessions_on_status"
    t.index ["workout_template_id"], name: "index_workout_sessions_on_workout_template_id"
    t.check_constraint "num_nonnulls(workout_template_id, routine_session_id) = 1", name: "workout_session_single_source"
    t.check_constraint "status::text = ANY (ARRAY['active'::character varying, 'completed'::character varying, 'canceled'::character varying]::text[])", name: "workout_sessions_status_valid"
    t.check_constraint "workout_template_name::text <> ''::text", name: "workout_sessions_template_name_present"
  end

  create_table "workout_template_exercise_options", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "workout_template_slot_id", null: false
    t.uuid "exercise_id", null: false
    t.integer "position", null: false
    t.boolean "is_default", default: false, null: false
    t.decimal "starting_load_value", precision: 10, scale: 2
    t.decimal "next_load_value", precision: 10, scale: 2
    t.decimal "progression_increment", precision: 10, scale: 2
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "calculated_next_load_value", precision: 10, scale: 2
    t.string "target_load_type"
    t.index ["exercise_id"], name: "index_workout_template_exercise_options_on_exercise_id"
    t.index ["workout_template_slot_id", "exercise_id"], name: "index_template_options_on_slot_and_exercise", unique: true
    t.index ["workout_template_slot_id", "position"], name: "index_template_options_on_slot_and_position"
    t.index ["workout_template_slot_id"], name: "idx_on_workout_template_slot_id_915eabb622"
    t.check_constraint "\"position\" > 0", name: "workout_template_options_position_positive"
    t.check_constraint "calculated_next_load_value IS NULL OR calculated_next_load_value >= 0::numeric", name: "workout_template_options_calculated_next_load_non_negative"
    t.check_constraint "next_load_value IS NULL OR next_load_value >= 0::numeric", name: "workout_template_options_next_load_non_negative"
    t.check_constraint "progression_increment IS NULL OR progression_increment >= 0::numeric", name: "workout_template_options_increment_non_negative"
    t.check_constraint "starting_load_value IS NULL OR starting_load_value >= 0::numeric", name: "workout_template_options_starting_load_non_negative"
    t.check_constraint "target_load_type::text = ANY (ARRAY['lb'::character varying, 'kg'::character varying, 'machine_stack'::character varying, 'plate_count'::character varying, 'bodyweight'::character varying, 'bodyweight_plus_added'::character varying, 'assisted'::character varying, 'none'::character varying]::text[])", name: "workout_template_options_target_load_type_valid"
  end

  create_table "workout_template_set_prescriptions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "workout_template_slot_id", null: false
    t.integer "position", null: false
    t.string "set_type", null: false
    t.integer "rep_min", null: false
    t.integer "rep_max", null: false
    t.string "load_strategy", null: false
    t.decimal "load_value", precision: 10, scale: 2
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["workout_template_slot_id", "position"], name: "index_template_sets_on_slot_and_position"
    t.index ["workout_template_slot_id"], name: "idx_on_workout_template_slot_id_3c71d1db64"
    t.check_constraint "\"position\" > 0", name: "workout_template_sets_position_positive"
    t.check_constraint "load_strategy::text = ANY (ARRAY['working_load'::character varying, 'percentage_of_working_load'::character varying, 'explicit'::character varying, 'bodyweight'::character varying, 'none'::character varying]::text[])", name: "workout_template_sets_load_strategy_valid"
    t.check_constraint "load_value IS NULL OR load_value >= 0::numeric", name: "workout_template_sets_load_value_non_negative"
    t.check_constraint "rep_max >= rep_min", name: "workout_template_sets_rep_range_valid"
    t.check_constraint "rep_min > 0", name: "workout_template_sets_rep_min_positive"
    t.check_constraint "set_type::text = ANY (ARRAY['warmup'::character varying, 'working'::character varying]::text[])", name: "workout_template_sets_type_valid"
  end

  create_table "workout_template_slots", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "workout_template_id", null: false
    t.integer "position", null: false
    t.string "label", null: false
    t.uuid "default_exercise_id", null: false
    t.integer "rest_seconds", default: 180, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["default_exercise_id"], name: "index_workout_template_slots_on_default_exercise_id"
    t.index ["workout_template_id", "position"], name: "idx_on_workout_template_id_position_6b6cc2278a"
    t.index ["workout_template_id"], name: "index_workout_template_slots_on_workout_template_id"
    t.check_constraint "\"position\" > 0", name: "workout_template_slots_position_positive"
    t.check_constraint "label::text <> ''::text", name: "workout_template_slots_label_present"
    t.check_constraint "rest_seconds >= 0", name: "workout_template_slots_rest_seconds_non_negative"
  end

  create_table "workout_templates", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.text "notes"
    t.datetime "archived_at"
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "focus_tags", default: [], null: false, array: true
    t.integer "display_position"
    t.index ["archived_at"], name: "index_workout_templates_on_archived_at"
    t.check_constraint "display_position > 0"
    t.check_constraint "name::text <> ''::text", name: "workout_templates_name_present"
    t.unique_constraint ["display_position"], deferrable: :deferred
  end

  add_foreign_key "activities", "activities", column: "manual_activity_id"
  add_foreign_key "api_tokens", "users"
  add_foreign_key "health_metrics", "users"
  add_foreign_key "routine_items", "exercises"
  add_foreign_key "routine_items", "routines", on_delete: :cascade
  add_foreign_key "routine_session_items", "exercises", on_delete: :nullify
  add_foreign_key "routine_session_items", "routine_items", on_delete: :nullify
  add_foreign_key "routine_session_items", "routine_sessions", on_delete: :cascade
  add_foreign_key "routine_sessions", "routines", on_delete: :nullify
  add_foreign_key "sessions", "users"
  add_foreign_key "workout_session_exercises", "exercises", column: "selected_exercise_id"
  add_foreign_key "workout_session_exercises", "routine_session_items"
  add_foreign_key "workout_session_exercises", "workout_sessions", on_delete: :cascade
  add_foreign_key "workout_session_exercises", "workout_template_exercise_options", on_delete: :nullify
  add_foreign_key "workout_session_exercises", "workout_template_slots", on_delete: :nullify
  add_foreign_key "workout_session_sets", "workout_session_exercises", on_delete: :cascade
  add_foreign_key "workout_session_sets", "workout_template_set_prescriptions", on_delete: :nullify
  add_foreign_key "workout_sessions", "routine_sessions"
  add_foreign_key "workout_sessions", "workout_templates"
  add_foreign_key "workout_template_exercise_options", "exercises"
  add_foreign_key "workout_template_exercise_options", "workout_template_slots", on_delete: :cascade
  add_foreign_key "workout_template_set_prescriptions", "workout_template_slots", on_delete: :cascade
  add_foreign_key "workout_template_slots", "exercises", column: "default_exercise_id"
  add_foreign_key "workout_template_slots", "workout_templates", on_delete: :cascade
end
