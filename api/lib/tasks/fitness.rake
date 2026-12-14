namespace :fitness do
  desc "Provision or update the single application user"
  task provision_user: :environment do
    email_address = ENV.fetch("FITNESS_USER_EMAIL")
    password = ENV.fetch("FITNESS_USER_PASSWORD")
    user = User.exists? ? User.sole : User.new
    user.email_address = email_address
    user.password = password
    user.password_confirmation = password
    user.save!

    puts "Provisioned #{user.email_address}"
  end
end
