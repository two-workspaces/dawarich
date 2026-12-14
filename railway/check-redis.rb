# frozen_string_literal: true

# Railway wrapper: can Dawarich reach Redis with REDIS_URL? Plain Ruby, no gems, so it runs
# in a fraction of a second before Rails boots.
# Exit 0 ok, 10 refused password, 12 not reachable (or still loading), 13 anything else.
# Prints "detail=..." on failure.
require 'socket'
require 'uri'
require 'timeout'

def fail_with(code, msg)
  puts "detail=#{msg}"
  exit code
end

begin
  uri = URI.parse(ENV.fetch('REDIS_URL', ''))
rescue URI::InvalidURIError => e
  fail_with 13, "REDIS_URL is not a valid address (#{e.message})"
end
fail_with 13, 'REDIS_URL is not a redis:// address' unless %w[redis rediss].include?(uri.scheme)
exit 0 if uri.scheme == 'rediss' # TLS: leave the check to the app
fail_with 13, 'REDIS_URL has no host' if uri.host.to_s.empty?

def command(sock, *args)
  sock.write("*#{args.size}\r\n" + args.map { |a| "$#{a.bytesize}\r\n#{a}\r\n" }.join)
  sock.gets.to_s.strip
end

host = uri.host.delete_prefix('[').delete_suffix(']')
begin
  Timeout.timeout(8) do
    sock = Socket.tcp(host, uri.port || 6379, connect_timeout: 5)
    user = URI.decode_www_form_component(uri.user.to_s)
    pass = URI.decode_www_form_component(uri.password.to_s)
    unless pass.empty?
      reply = user.empty? || user == 'default' ? command(sock, 'AUTH', pass) : command(sock, 'AUTH', user, pass)
      fail_with 10, reply unless reply == '+OK'
    end
    reply = command(sock, 'PING')
    fail_with 12, reply if reply.start_with?('-LOADING')
    fail_with 10, reply if reply.start_with?('-NOAUTH', '-WRONGPASS')
    fail_with 13, reply unless reply == '+PONG'
    sock.close
  end
rescue SocketError, SystemCallError, IOError, Timeout::Error => e
  fail_with 12, "#{e.class}: #{e.message}"
end
exit 0
