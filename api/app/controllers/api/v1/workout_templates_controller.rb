module Api
  module V1
    class WorkoutTemplatesController < ApplicationController
      rescue_from ActiveRecord::RecordNotFound, with: :render_not_found
      rescue_from ActiveRecord::RecordInvalid, with: :render_record_invalid
      rescue_from ActiveRecord::StaleObjectError, with: :render_conflict

      def index
        render_templates(status: params.fetch(:status, "active"), query: params[:q], limit:, offset:)
      end

      # Local sessions can already reference every nested UUID in the plan.
      def offline
        id = WorkoutTemplate.type_for_attribute("id").cast(params.require(:client_id))
        return render_invalid_plan unless id && template_payload[:slots].present?

        template = WorkoutTemplate.transaction do
          record = offline_template(id)
          WorkoutTemplates::Save.call(template: record, payload: template_payload.except(:archived_at), offline: true)
        end
        render_resource(
          :workout_template, template, serializer: Api::V1::WorkoutTemplateSerializer,
          serializer_options: workout_template_serializer_options([ template ])
        )
      rescue ActiveRecord::RecordNotUnique
        render_conflict
      rescue ActiveRecord::InvalidForeignKey
        render_invalid_plan
      end

      def reorder
        entries = params.expect(workout_templates: [ [ :id, :lock_version ] ])
        WorkoutTemplates::Reorder.call(entries)
        render_templates(status: "active", query: nil, limit: entries.size, offset: 0)
      rescue ActionController::ParameterMissing, WorkoutTemplates::Reorder::InvalidOrder
        render_api_error(
          field: "workout_templates",
          code: ERROR_CODE_INVALID,
          message: "Include each active workout exactly once with its current version.",
          status: :unprocessable_content
        )
      rescue WorkoutTemplates::Reorder::StaleOrder
        render_api_error(
          field: "workout_templates",
          code: ERROR_CODE_STALE,
          message: "Workouts changed on another device. Refresh before reordering.",
          status: :conflict
        )
      end

      def show
        render_resource(
          :workout_template,
          workout_template,
          serializer: Api::V1::WorkoutTemplateSerializer,
          serializer_options: workout_template_serializer_options([ workout_template ])
        )
      end

      def create
        template = WorkoutTemplates::Save.call(
          template: WorkoutTemplate.new,
          payload: template_payload
        )

        render_resource(
          :workout_template,
          template,
          serializer: Api::V1::WorkoutTemplateSerializer,
          serializer_options: workout_template_serializer_options([ template ], load_completed_history: false),
          status: :created
        )
      end

      def update
        template = WorkoutTemplates::Save.call(
          template: workout_template,
          payload: template_payload
        )

        render_resource(
          :workout_template,
          template,
          serializer: Api::V1::WorkoutTemplateSerializer,
          serializer_options: workout_template_serializer_options([ template ])
        )
      end

      private

      def offline_template(id)
        if template_payload[:lock_version].nil?
          raise ActiveRecord::StaleObjectError if WorkoutTemplate.exists?(id:)

          return WorkoutTemplate.new(id:)
        end

        template = WorkoutTemplate.lock.find(id)
        slots = template.slots.reorder(:id).lock.pluck(:id, :lock_version).to_h
        expected = params.permit(base_slots: [ :id, :lock_version ]).fetch(:base_slots, [])
        versions = expected.map { |entry| [ entry[:id].to_s.downcase, entry[:lock_version] ] }.to_h
        unless template.archived_at.nil? && template.lock_version == template_payload[:lock_version] && slots == versions
          raise ActiveRecord::StaleObjectError
        end

        template
      end

      def render_invalid_plan
        render_api_error(field: "workout_template", code: ERROR_CODE_INVALID,
                         message: "Check the workout and exercises.", status: :unprocessable_content)
      end

      def render_templates(status:, query:, limit:, offset:)
        templates = WorkoutTemplate
                    .includes(slots: [
                      :default_exercise,
                      :set_prescriptions,
                      { exercise_options: :exercise }
                    ])
                    .order(:display_position, :name, :id)
        templates = apply_status_filter(templates, status)
        templates = apply_search(templates, query)
        total = templates.count
        templates = templates.limit(limit).offset(offset)

        render_collection(
          :workout_templates,
          templates,
          serializer: Api::V1::WorkoutTemplateSerializer,
          serializer_options: workout_template_serializer_options(templates),
          meta: { limit:, offset:, total: }
        )
      end

      def workout_template
        @workout_template ||= WorkoutTemplate
                              .includes(slots: [
                                :default_exercise,
                                :set_prescriptions,
                                { exercise_options: :exercise }
                              ])
                              .find(params[:id])
      end

      def workout_template_serializer_options(templates, load_completed_history: true)
        option_ids = templates.flat_map do |template|
          template.slots.flat_map { |slot| slot.exercise_options.map(&:id) }
        end
        completed_option_ids = if option_ids.empty? || !load_completed_history
          []
        else
          WorkoutSessionExercise
            .joins(:workout_session)
            .where(
              workout_template_exercise_option_id: option_ids,
              workout_sessions: { status: "completed" }
            )
            .distinct
            .pluck(:workout_template_exercise_option_id)
        end

        completed_history_by_option_id = option_ids.index_with(false)
        completed_option_ids.each { |option_id| completed_history_by_option_id[option_id] = true }

        { completed_history_by_option_id: }
      end

      def template_payload
        @template_payload ||= params.require(:workout_template).permit(
          :name,
          :notes,
          :archived_at,
          :lock_version,
          { focus_tags: [] },
          slots: [
            :id,
            :position,
            :label,
            :default_exercise_id,
            :rest_seconds,
            :lock_version,
            {
              exercise_options: [
                :id,
                :position,
                :exercise_id,
                :is_default,
                :starting_load_value,
                :next_load_value,
                :progression_increment
              ],
              set_prescriptions: [
                :id,
                :position,
                :set_type,
                :rep_min,
                :rep_max,
                :load_strategy,
                :load_value
              ]
            }
          ]
        )
      end

      def apply_status_filter(templates, status)
        case status
        when "all"
          templates
        when "archived"
          templates.where.not(archived_at: nil)
        else
          templates.where(archived_at: nil)
        end
      end

      def apply_search(templates, query)
        query = query.to_s.strip
        return templates if query.blank?

        pattern = "%#{WorkoutTemplate.sanitize_sql_like(query)}%"
        templates.where("name ILIKE :query", query: pattern)
      end

      def limit
        requested = params.fetch(:limit, 50).to_i
        requested.clamp(1, 100)
      end

      def offset
        requested = params.fetch(:offset, 0).to_i
        [ requested, 0 ].max
      end

      def render_record_invalid(error)
        render_validation_errors(error.record)
      end

      def render_not_found
        render_api_error(
          field: "id",
          code: ERROR_CODE_NOT_FOUND,
          message: "Workout template not found",
          status: :not_found
        )
      end

      def render_conflict
        render_api_error(
          field: "lock_version",
          code: ERROR_CODE_STALE,
          message: "Workout template has been changed by another request",
          status: :conflict
        )
      end
    end
  end
end
