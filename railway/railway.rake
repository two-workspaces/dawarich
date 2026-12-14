# frozen_string_literal: true

# Railway template: first admin, demo-password guard and upstream's seeds (railway/setup.rb).
namespace :railway do
  desc 'Create the first admin from ADMIN_EMAIL / ADMIN_PASSWORD, then run the seeds'
  task setup: :environment do
    load '/usr/local/share/railway/setup.rb'
  end
end
