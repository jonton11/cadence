# Read existing installations only. All new logins issue Rails sessions.
class ApiToken < ApplicationRecord
  belongs_to :user

  def self.find_by_token(token)
    find_by(token_digest: Digest::SHA256.hexdigest(token)) if token.present?
  end
end
