module Api
  module V1
    class ActivityImportsController < ApplicationController
      include ActivityCreation

      def create
        payload = params.expect(activity_import: [
          :source, workout: [ :id, :workout_type, :started_at, :ended_at, :duration_seconds, :average_bpm, :active_kcal, :distance_m ]
        ])
        source = payload[:source]
        unless Activity::IMPORT_SOURCES.include?(source)
          return render_api_error(field: :source, code: ERROR_CODE_INVALID, message: "Unsupported import source",
                                  status: :unprocessable_content)
        end

        workout = payload.require(:workout)
        unless Activity.type_for_attribute("id").cast(workout[:id])
          return render_api_error(field: :id, code: ERROR_CODE_INVALID, message: "Expected a workout UUID",
                                  status: :unprocessable_content)
        end

        create_activity(workout, source:)
      end
    end
  end
end
