require "test_helper"
require "open3"
require "socket"

# What bin/prepare.rb and script/sync_databases_s3.rb do with an event's database
# when it isn't here, or can't be fetched. They run as programs, with a stand-in for S3.
class EventStorageTest < ActiveSupport::TestCase
  EVENT = '2099-boston.sqlite3'

  setup do
    @dir = Dir.mktmpdir
    @file = File.join(@dir, 'db', EVENT)
    FileUtils.mkdir_p File.dirname(@file)
    File.write File.join(@dir, 'db/showcases.yml'), YAML.dump(2099 => { 'boston' => { name: 'Boston', region: 'iad' } })
    @event = make_event('Stored')
    @stored = { "db/#{EVENT}" => @event }
    @failures = []
    @server = TCPServer.new('127.0.0.1', 0)
    @thread = Thread.new { loop { serve @server.accept } }
  end

  teardown do
    @thread.kill
    @server.close
    FileUtils.rm_rf @dir
  end

  test "an event that isn't here is fetched" do
    output, ok = prepare
    assert ok, output
    assert_equal 'Stored', event_name
  end

  test "an event that can't be fetched is left alone, and the others are still prepared" do
    @failures = [403]
    other = File.join(@dir, 'db/2099-salem.sqlite3')
    @stored['db/2099-salem.sqlite3'] = @event

    output, ok = prepare(@file, other)
    assert_not ok
    assert_match(/Not prepared: #{EVENT}$/, output)
    assert_not File.exist?(@file), 'a new event was made'
    assert_equal 'Stored', event_name(other)
  end

  test "an old copy isn't touched when the newer one can't be fetched" do
    File.binwrite @file, make_event('Old')
    old = Time.now - 3600
    File.utime old, old, @file
    FileUtils.mkdir_p File.join(@dir, 'inventory')
    File.write File.join(@dir, 'inventory/iad.json'), { EVENT => { 'last_modified' => Time.now.utc.inspect } }.to_json

    @failures = [403]
    assert_not prepare.last
    assert_equal ['Old', old.to_i], [event_name, File.mtime(@file).to_i]

    assert prepare.last
    assert_equal 'Stored', event_name
  end

  test "a failure that passes is tried again" do
    @failures = [503, 503]
    output, ok = prepare
    assert ok, output
    assert_equal 'Stored', event_name
  end

  test "the empty file that a visit leaves is replaced" do
    File.write @file, ''
    assert prepare.last
    assert_equal 'Stored', event_name

    File.unlink @file
    SQLite3::Database.new(@file) { |db| db.execute 'CREATE TABLE schema_migrations (version varchar)' }
    assert prepare.last
    assert_equal 'Stored', event_name
  end

  test "an event that's being written isn't replaced" do
    File.binwrite @file, make_event('Here')
    SQLite3::Database.new(@file) do |db|
      db.execute 'BEGIN EXCLUSIVE'
      prepare
      db.execute 'COMMIT'
    end
    assert_equal 'Here', event_name
  end

  # A dry run, as after an upload it tells our own server.
  test "an empty file isn't uploaded in place of an event" do
    @stored_at = Time.now - 3600
    File.write @file, ''
    output, ok = sync
    assert ok, output
    assert_match(/Skip upload/, output)
    assert_match(/^Uploads: 0$/, output)

    File.binwrite @file, make_event('Changed')
    output, ok = sync
    assert ok, output
    assert_match(/^Uploads: 1$/, output)
  end

  private

  # The test database, which has an event and every migration.
  def make_event(name)
    file = File.join(@dir, 'made.sqlite3')
    FileUtils.rm_f file
    SQLite3::Database.new(Event.connection_db_config.database) { |db| db.execute 'VACUUM INTO ?', [file] }
    SQLite3::Database.new(file) do |db|
      Dir["db/migrate/2*"].each { |path| db.execute 'INSERT OR IGNORE INTO schema_migrations VALUES (?)', [path[/\d+/]] }
      db.execute 'UPDATE events SET name = ?', [name]
    end
    File.binread(file)
  end

  def event_name(file = @file)
    SQLite3::Database.new(file) { |db| return db.get_first_value('SELECT name FROM events') }
  end

  def prepare(*files) = program('bin/prepare.rb', *(files.presence || [@file]))
  def sync = program('script/sync_databases_s3.rb', '--safe', '--dry-run', '--only', EVENT)

  def program(*command)
    env = { 'RAILS_DB_VOLUME' => File.join(@dir, 'db'), 'AWS_ACCESS_KEY_ID' => 'x', 'AWS_SECRET_ACCESS_KEY' => 'x',
      'AWS_ENDPOINT_URL_S3' => "http://127.0.0.1:#{@server.addr[1]}", 'BUCKET_NAME' => 'showcase',
      'FLY_REGION' => nil, 'DATABASE_URL' => nil, 'SENTRY_DSN' => nil }
    output, status = Open3.capture2e(env, 'ruby', *command)
    [output, status.success?]
  end

  def serve(socket)
    Thread.new do
      while (line = socket.gets)
        method, path = line.split
        nil until socket.gets.chomp.empty?
        status, content = respond(path)
        socket.write "HTTP/1.1 #{status} X\r\nContent-Length: #{content.bytesize}\r\nETag: \"x\"\r\nLast-Modified: #{(@stored_at || Time.now).httpdate}\r\n\r\n"
        socket.write content unless method == 'HEAD'
      end
    rescue SystemCallError, IOError
      # they hung up
    end
  end

  def respond(path)
    key = path.delete_prefix('/showcase').delete_prefix('/')
    if key.empty?
      [200, '']
    elsif key.start_with?('?')
      [200, '<ListBucketResult><IsTruncated>false</IsTruncated></ListBucketResult>']
    elsif (failure = @failures.shift)
      [failure, '<Error><Code>Failed</Code></Error>']
    elsif @stored[key]
      [200, @stored[key]]
    else
      [404, '<Error><Code>NoSuchKey</Code></Error>']
    end
  end
end
