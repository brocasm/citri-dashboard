$stdout.sync = true
require 'rack'
require 'rack/mock'
require 'tmpdir'
require 'fileutils'
require '/src/lib/citri/dashboard/middleware'
ENGINE = Class.new do
  def observe; end
end.new
INNER = ->(env) { [200, { 'content-type' => 'text/plain' }, ['inner']] }
Dir.mktmpdir do |root|
  secret = File.join(root, '..', 'outside-secret.txt')
  File.write(secret, 'TOP-SECRET-OUTSIDE-ROOT')
  File.symlink(secret, File.join(root, 'symlink.txt'))
  m = Citri::Dashboard::Middleware.new(INNER, ENGINE, build_root: root)
  env = Rack::MockRequest.env_for('/monitor/symlink.txt', 'HTTP_HOST' => '127.0.0.1')
  status, headers, body = m.call(env)
  data = +''
  body.each { |chunk| data << chunk.to_s }
  puts "status=#{status} content-length=#{headers['content-length'].inspect} leaked=#{data.include?('TOP-SECRET-OUTSIDE-ROOT')}"
end
