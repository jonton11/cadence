module ActivityCreation
  private

  def create_activity(payload, source: "manual")
    attributes = payload.to_h.symbolize_keys
    %i[started_at ended_at].each do |field|
      next if attributes[field].blank?

      begin
        attributes[field] = Time.iso8601(attributes[field])
      rescue ArgumentError, TypeError
        return render_api_error(field:, code: ApplicationController::ERROR_CODE_INVALID, status: :unprocessable_content,
                                message: "#{field.to_s.humanize} must be a valid ISO-8601 timestamp")
      end
    end

    result = Activities::Create.call(attributes:, source:)
    render_resource(:activity, result.activity, serializer: Api::V1::ActivitySerializer,
                    status: result.created ? :created : :ok)
  rescue ActiveRecord::RecordInvalid => error
    render_validation_errors(error.record)
  end
end
