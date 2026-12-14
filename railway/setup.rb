# frozen_string_literal: true

# Railway wrapper, run by `rake railway:setup` (railway.rake) after the migrations on every boot:
#   1. while the database has no user, create the admin from ADMIN_EMAIL / ADMIN_PASSWORD.
#      This runs before upstream's seeds, whose first step creates demo@dawarich.app with a
#      published password whenever the users table is empty, so that account is never made.
#   2. an account still on one of upstream's published demo passwords gets a random one.
#   3. upstream's seeds (countries, time zones, regions, default tags), as its entrypoint does.

if User.none?
  email = ENV.fetch('ADMIN_EMAIL', '').strip.downcase
  password = ENV.fetch('ADMIN_PASSWORD', '')
  user = User.new(email: email, password: password, password_confirmation: password,
                  admin: true, status: :active, active_until: 100.years.from_now)
  user.save!
  puts "[railway] created the admin account #{email}"
end

%w[demo@dawarich.app].each do |demo|
  user = User.find_by(email: demo)
  next unless user
  next unless %w[safepassword password].any? { |pw| user.valid_password?(pw) }

  random = SecureRandom.alphanumeric(32)
  user.update!(password: random, password_confirmation: random)
  puts "[railway] #{demo} had upstream's published demo password; it now has a random one"
end

Rails.application.load_seed
puts '[railway] seeds done'
