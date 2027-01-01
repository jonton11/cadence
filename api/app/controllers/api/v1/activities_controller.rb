module Api
  module V1
    class ActivitiesController < ApplicationController
      include ActivityCreation

      rescue_from ActiveRecord::RecordNotFound, with: :render_not_found

      def index
        scope = params[:include_imports] == "true" ? Activity.combined.preload(:manual_activity) : Activity.manual
        activities = scope.order(started_at: :desc, created_at: :desc)
        total = activities.count
        activities = activities.limit(limit).offset(offset)

        render_collection(
          :activities,
          activities,
          serializer: Api::V1::ActivitySerializer,
          meta: { limit:, offset:, total: }
        )
      end

      def show
        render_resource(:activity, activity, serializer: Api::V1::ActivitySerializer)
      end

      def create
        create_activity(params.expect(activity: [ :id, :kind, :started_at, :ended_at, :notes, focus_tags: [] ]))
      end

      private

      def activity
        @activity ||= Activity.find(params[:id])
      end

      def limit
        params.fetch(:limit, 50).to_i.clamp(1, 100)
      end

      def offset
        [ params.fetch(:offset, 0).to_i, 0 ].max
      end

      def render_not_found
        render_api_error(
          field: "id",
          code: ERROR_CODE_NOT_FOUND,
          message: "Activity not found",
          status: :not_found
        )
      end
    end
  end
end
