# frozen_string_literal: true

# Railway wrapper, run by `rake railway:setup` (railway.rake) after the migrations on every boot:
#   1. while the database has no user, create the admin from ADMIN_EMAIL / ADMIN_PASSWORD.
#      Since 1.26.0 upstream leaves this to a public /setup page that is open to anyone until an
#      account exists (before that its seeds made demo@dawarich.app with a published password).
#      The admin exists before the web server starts, so that page is never open.
#   2. an account still on one of upstream's published demo passwords gets a random one.
#   3. upstream's seeds (countries, time zones, regions, default tags), as its entrypoint does,
#      with the big shape files sent to PostGIS in batches.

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

# Upstream's seeds load the time-zone shapes (12 MB of GeoJSON) and the region shapes (4.8 MB)
# with one SQL statement each. Parsing that inside one Postgres backend took about 350 MB and
# got PostGIS killed under Railway's 0.5 GB limit, so the same SQL runs here on batches of
# features. Only while the loaders are the 1.25.0 code this was written against (checksums, same in 1.26.6);
# after an upgrade that changes them, upstream's own loaders run.
module RailwayBatchedShapes
  LOADERS = {
    'app/services/timezones/load_boundaries.rb' => '40d4cf8aeb564266928f9ce09792442680dfd5ccc160153393ee94c02dabeb18',
    'app/services/achievements/load_regions.rb' => '2ea4cd29d542e0e7b8419664c815cd437ee1cd67e1219ee5b033c71c39a8b887'
  }.freeze

  def self.unchanged?
    LOADERS.all? { |path, sha| Digest::SHA256.file(Rails.root.join(path)).hexdigest == sha }
  rescue StandardError
    false
  end

  def self.batches(geojson, size)
    JSON.parse(geojson).fetch('features').each_slice(size).map do |features|
      { 'type' => 'FeatureCollection', 'features' => features }.to_json
    end
  end

  module Timezones
    def call
      geojson = Zlib::GzipReader.open(@path, &:read)
      Timezone.transaction do
        Timezone.delete_all
        RailwayBatchedShapes.batches(geojson, 20).each do |batch|
          Timezone.connection.execute(Timezone.sanitize_sql_array([self.class::INSERT_SQL, batch]))
        end
      end
      Timezone.connection.execute('ANALYZE timezones')
    end
  end

  module Regions
    def call
      raise self.class::MissingCountriesError, self.class::MISSING_COUNTRIES if Country.none?

      geojson = File.read(Rails.root.join(self.class::ASSET_PATH))
      disputed = Achievements::Registry::DISPUTED_SUBDIVISIONS
      RailwayBatchedShapes.batches(geojson, 200).each do |batch|
        Region.connection.execute(Region.sanitize_sql_array([self.class::UPSERT_SQL, batch, disputed]))
      end
      Region.where(code: disputed).delete_all
      Region.connection.execute(self.class::REPAIR_SQL)
    end
  end
end

if RailwayBatchedShapes.unchanged?
  Timezones::LoadBoundaries.prepend(RailwayBatchedShapes::Timezones)
  Achievements::LoadRegions.prepend(RailwayBatchedShapes::Regions)
else
  puts "[railway] upstream's shape loaders changed; running them as they are"
end

Rails.application.load_seed
puts '[railway] seeds done'
