class Current < ActiveSupport::CurrentAttributes
  attribute :session, :user, :api_token
end
