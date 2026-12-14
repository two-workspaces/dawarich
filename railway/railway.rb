# frozen_string_literal: true

# Railway template (github.com/two-workspaces/dawarich): loaded last among the initializers.
require 'ipaddr'

module RailwayTemplate
  # Railway's edge sends X-Forwarded-For as "client, edge" where the edge address is public,
  # so Rack would take the edge for the client and every visitor would share one IP in
  # Rack::Attack's sign-in throttle (20 per minute) and in Devise's sign-in records. The edge
  # sets X-Real-IP to the client and replaces any value a client sends; requests reach the
  # container from 100.64.0.0/10.
  class RealIp
    EDGE = IPAddr.new('100.64.0.0/10')

    def initialize(app)
      @app = app
    end

    def call(env)
      real = env['HTTP_X_REAL_IP'].to_s.strip
      if !real.empty? && from_edge?(env['REMOTE_ADDR'])
        begin
          IPAddr.new(real)
          env['HTTP_X_FORWARDED_FOR'] = real
        rescue IPAddr::InvalidAddressError
          # leave the request as it came
        end
      end
      @app.call(env)
    end

    private

    def from_edge?(addr)
      EDGE.include?(IPAddr.new(addr.to_s))
    rescue IPAddr::InvalidAddressError
      false
    end
  end
end

Rails.application.config.middleware.insert_before 0, RailwayTemplate::RealIp

# APPLICATION_PROTOCOL=https turns on force_ssl, which answers plain http with a redirect.
# Railway's healthcheck is plain http without X-Forwarded-Proto and only a 200 passes, so the
# health endpoint is left out of the redirect (it is already left out of host checks upstream).
if Rails.application.config.force_ssl
  Rails.application.config.ssl_options = (Rails.application.config.ssl_options || {}).merge(
    redirect: { exclude: ->(request) { request.path.start_with?('/api/v1/health') } }
  )
end
