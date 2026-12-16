class AllowNutritionHealthMetrics < ActiveRecord::Migration[8.1]
  ORIGINAL = {
    "body_weight" => "kg", "body_fat_percentage" => "percent", "steps" => "count",
    "active_energy" => "kcal", "sleep_duration" => "minutes", "resting_heart_rate" => "bpm"
  }.freeze
  NUTRITION = {
    "dietary_energy" => "kcal", "protein" => "g", "carbohydrates" => "g", "total_fat" => "g"
  }.freeze

  def up
    replace_checks(ORIGINAL.merge(NUTRITION))
  end

  def down
    # PostgreSQL validates the old rules before committing. A rollback with
    # nutrition records must fail atomically rather than deleting history.
    replace_checks(ORIGINAL)
  end

  private

  def replace_checks(units)
    remove_check_constraint :health_metrics, name: "health_metrics_kind_valid"
    remove_check_constraint :health_metrics, name: "health_metrics_kind_unit_valid"
    kinds = units.keys.map { |kind| connection.quote(kind) }.join(", ")
    pairs = units.map { |kind, unit| "(kind = #{connection.quote(kind)} AND unit = #{connection.quote(unit)})" }
    add_check_constraint :health_metrics, "kind IN (#{kinds})", name: "health_metrics_kind_valid"
    add_check_constraint :health_metrics, pairs.join(" OR "), name: "health_metrics_kind_unit_valid"
  end
end
