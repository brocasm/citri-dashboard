# frozen_string_literal: true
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
APP = Citri::Dashboard::Middleware.new(INNER, ENGINE)

def body_text(body)
  if body.respond_to?(:call)
    '<callable-body>'
  else
    body.each.to_a.map(&:to_s).join
  end
rescue StandardError => e
  "<body-read-error #{e.class}>"
end

def run(path, host: '127.0.0.1:8080', method: 'GET')
  env = Rack::MockRequest.env_for(path, method: method, 'HTTP_HOST' => host)
  status, headers, body = APP.call(env)
  [status, body_text(body)[0, 60], headers['allow']]
rescue StandardError => e
  ["RAISE #{e.class}", e.message[0, 60], nil]
end

puts '== A. query params limit[] / nested =='
['/metrics?limit[]=1', '/metrics?limit[a]=1', '/metrics?limit=1', '/metrics?all_requests[]=true'].each do |p|
  puts "#{p}  =>  #{run(p).inspect}"
end

puts '== B. Host validation variants (target: /metrics) =='
hosts = ['127.0.0.1:8080', 'localhost', 'LOCALHOST', 'localhost.', '[::1]:8080', nil, '', 'example.org',
         '127.1', '0177.0.0.1', '2130706433', '999.999.1.1', '127.0.0.1:99999', '127.0.0.1:0',
         '127.0.0.1:0080', '[::ffff:127.0.0.1]:80', '[::1%eth0]:80', '[::2]:80', '0.0.0.0:80',
         '::1', '[::1]:', '127.0.0.1:65536', "127.0.0.1:80\n", 'localhost:8080:90']
hosts.each do |h|
  env = Rack::MockRequest.env_for('/metrics', 'HTTP_HOST' => h)
  status, = APP.call(env)
  puts format('%-24s -> %s', h.inspect, status)
end

puts '== C. /monitor traversal & encoding probes =='
Dir.mktmpdir do |root|
  outside_secret = File.join(root, '..', 'outside-secret.txt')
  File.write(outside_secret, 'TOP-SECRET-OUTSIDE-ROOT')
  File.write(File.join(root, 'index.html'), '<!doctype html>')
  FileUtils.mkdir_p(File.join(root, '_app', 'immutable'))
  File.write(File.join(root, '_app', 'immutable', 'app.js'), 'console.log(1)')
  File.write(File.join(root, 'sub.txt'), 'in-root')
  File.symlink(outside_secret, File.join(root, 'symlink.txt'))

  m = Citri::Dashboard::Middleware.new(INNER, ENGINE, build_root: root)
  paths = ['/monitor', '/monitor/', '/monitor/sub.txt',
           '/monitor/../outside-secret.txt',
           '/monitor/%2e%2e/outside-secret.txt',
           '/monitor/%252e%252e/outside-secret.txt',
           '/monitor/%25252e%25252e/outside-secret.txt',
           '/monitor/..%2foutside-secret.txt',
           '/monitor/%00', '/monitor/sub%00.txt',
           '/monitor/x%00y', '/monitor/%2e/hidden',
           '/monitor/symlink.txt',
           '/monitor/./sub.txt', '/monitor//sub.txt',
           '/monitor/_app/%2f%2e%2e/outside-secret.txt']
  paths.each do |p|
    res = begin
      env = Rack::MockRequest.env_for(p, 'HTTP_HOST' => '127.0.0.1')
      status, headers, body = m.call(env)
      text = body_text(body)
      leak = text.include?('TOP-SECRET-OUTSIDE-ROOT') ? ' ** LEAKED OUTSIDE ROOT **' : ''
      format('%-42s -> %s ct=%s cc=%s%s', p, status, headers['content-type'].to_s[0, 20], headers['cache-control'].to_s[0, 10], leak)
    rescue StandardError => e
      format('%-42s -> RAISE %s: %s', p, e.class, e.message)
    end
    puts res
  end
  puts '-- methods on /monitor --'
  %w[POST PUT DELETE OPTIONS HEAD].each do |meth|
    res = begin
      env = Rack::MockRequest.env_for('/monitor/index.html', method: meth, 'HTTP_HOST' => '127.0.0.1')
      status, headers, = m.call(env)
      format('%-8s -> %s allow=%s ct=%s', meth, status, headers['allow'], headers['content-type'].to_s[0, 20])
    rescue StandardError => e
      format('%-8s -> RAISE %s: %s', meth, e.class, e.message)
    end
    puts res
  end
  env = Rack::MockRequest.env_for('/monitor/symlink.txt', 'HTTP_HOST' => '127.0.0.1')
  _s, _h, body = m.call(env)
  puts "symlink content: #{body_text(body)[0, 40].inspect}"
  puts '-- immutable cc with encoded i (%69) --'
  env = Rack::MockRequest.env_for('/monitor/_app/%69mmutable/app.js', 'HTTP_HOST' => '127.0.0.1')
  status, headers, = m.call(env)
  puts "encoded-immutable -> #{status} cc=#{headers['cache-control']}"
end

puts '== D. Rack internals =='
puts "unescape_path('%00') = #{Rack::Utils.unescape_path('%00').inspect}"
puts "clean_path_info '/../x' = #{Rack::Utils.clean_path_info('/../x').inspect}"
puts "clean_path_info('/%2e%2e/x') = #{Rack::Utils.clean_path_info('/%2e%2e/x').inspect}"
puts "Rack version = #{Rack.release}"

puts '== E. Rack::Files direct (defense layer check) =='
Dir.mktmpdir do |root|
  outside_secret = File.join(root, '..', 'outside-secret.txt')
  File.write(outside_secret, 'TOP-SECRET-OUTSIDE-ROOT')
  f = Rack::Files.new(root)
  ['/../outside-secret.txt', '/%2e%2e/outside-secret.txt'].each do |p|
    status, _h, body = f.call(Rack::MockRequest.env_for(p))
    text = body_text(body)
    puts "Rack::Files #{p} -> #{status} leak=#{text.include?('TOP-SECRET-OUTSIDE-ROOT')}"
  end
end

puts '== F. recorder poison / sanitization sanity =='
require '/src/lib/citri/dashboard/recorder'
bad_engine = Class.new do
  def initialize; @obs = []; end

  def observe(&b); @obs << b; self; end

  def emit(ev, f); @obs.each { |o| o.call(ev, f) }; end
end.new
r = Citri::Dashboard::Recorder.new(bad_engine)
bad_engine.emit(:start, { id: "a\ncntrl\u00e9\u0000", prompt_tokens: 'x', limit: 1.5 })
bad_engine.emit(:progress, { id: "a\ncntrl\u00e9", processed: 'bogus', total: 10, cache_session: 'notint', cache_key: 42 })
bad_engine.emit(:finish, { id: "a\ncntrl\u00e9", finish: "err\ninj", error: "Evil\nHeader", usage: { prompt_tokens: 1.9 }, timings: { prompt_ms: Float::INFINITY, predicted_per_second: 'NaN' } })
sn = r.snapshot
req = sn[:requests].first
puts "finish=#{req[:finish].inspect} error_class=#{req[:error_class].inspect}"
puts "id=#{req[:id].inspect} pt=#{req[:prompt_tokens]} pms=#{req[:prompt_ms]} dts=#{req[:decode_tok_s]}"
puts "cache_key=#{req[:cache_key].inspect} cs=#{req[:cache_session].inspect}"
require 'json'
puts "json-generate ok: #{!JSON.generate(sn).nil?}"
puts '== done =='
