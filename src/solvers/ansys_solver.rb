# frozen_string_literal: true

require 'fileutils'
require 'csv'
require_relative 'solver'
require_relative '../simple_logger'

# Solver built on ANSYS MAPDL in batch mode (-b).
#
# Uses the same file protocol as the COMSOL solver, but instead of a .mph model
# it works with an APDL template: parameter values are substituted into the
# assignment lines (e.g. `HPIEZO=2e-3`), then the model is solved in a separate
# working directory. Every `LABEL= value` pair the APDL code writes through
# `/OUTPUT,F_R,res` (including the `|LABEL|= value` form) is parsed, and
# `solver.ansys.objective` selects which labels form the objective and the
# constraints, so metric names are fully up to the template.
#
# Several MAPDL instances run in parallel, each in its own slot: the `workers`
# parameter sets the number of concurrent processes, `np` - the number of
# compute threads inside each process (the `-np` switch).
class AnsysSolver < Solver
  DEFAULT_TIMEOUT = 300
  MAX_ATTEMPTS = 2
  DEFAULT_OBJECTIVE_METRIC = 'UZMAX'
  DEFAULT_OBJECTIVE_DIRECTION = :maximize
  DEFAULT_CONSTRAINT_PENALTY = 20.0
  DIRECTIONS = {
    'max' => :maximize, 'maximize' => :maximize,
    'min' => :minimize, 'minimize' => :minimize
  }.freeze
  # A `LABEL= value` pair of the result file; `LABEL` may be wrapped in `|...|`.
  METRIC_PATTERN = /([A-Za-z_][A-Za-z0-9_]*)\|?\s*=\s*([-+]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eEdD][-+]?\d+)?)/

  attr_reader :metrics_path, :objective_metric, :objective_direction, :constraints

  def initialize(config, logger: SimpleLogger.new)
    @config = config
    @logger = logger
    @options = config.ansys_options
    @names = config.parameter_names

    @template_path = @options['template'] ||
                     raise(ArgumentError, "solver.ansys.template is not set in the configuration")
    @work_root = @options['work_root'] || File.join('work_dir', 'ansys_runs')
    @workers = [(@options['workers'] || 1).to_i, 1].max
    @np = [(@options['np'] || 1).to_i, 1].max
    @timeout = (@options['timeout'] || DEFAULT_TIMEOUT).to_i
    @keep_artifacts = @options['keep_artifacts'] ? true : false
    @exe = @options['ansys_exe'] || self.class.detect_exe
    @license_file = @options['license_file']
    @objective = @options['objective'] || {}
    @metrics_path = @options['metrics_csv']
    @result_file = @options['result_file']

    @objective_metric = parse_objective_metric(@objective)
    @objective_direction = parse_objective_direction(@objective)
    @constraints = parse_constraints(@objective)
    @extra_metrics = Array(@options['metrics']).map { |name| name.to_s.strip }.reject(&:empty?)

    @template = File.binread(@template_path)
    @result_file ||= detect_result_file(@template)
    @records = {}
    @run_counter = 0
    @run_id_mutex = Mutex.new

    FileUtils.mkdir_p(@work_root)
    validate_template!
    warn_about_unknown_metric_labels
  end

  # Labels that must be present in the result file for a run to count as valid.
  def required_metrics
    ([@objective_metric] + @constraints.map { |constraint| constraint[:metric] }).uniq
  end

  # Labels reported in the metrics CSV and the results JSON: the objective, the
  # constraints and anything listed in `solver.ansys.metrics`.
  def reported_metrics
    (required_metrics + @extra_metrics).uniq
  end

  # Case-insensitive lookup of a metric label in a parsed result hash.
  def metric_value(metrics, name)
    return nil if metrics.nil?

    key = metrics.keys.find { |metric_name| metric_name.casecmp?(name) }
    key.nil? ? nil : metrics[key]
  end

  def evaluate_batch(candidates)
    return [] if candidates.empty?

    started = Time.now
    chunk_size = [@workers * 4, 1].max
    fitness = []
    failed = 0

    # Large batches (hundreds of points) are split into chunks: metrics are
    # written after each chunk, so a single stuck run does not wipe out all the progress.
    candidates.each_slice(chunk_size) do |slice|
      records = run_batch(slice)
      append_metrics(records)
      failed += records.count { |record| !record[:ok] }
      fitness.concat(records.map { |record| record[:fitness] })
    end

    @logger.log(
      "ANSYS: #{candidates.size} points in #{(Time.now - started).round(1)} s" \
      "#{failed.positive? ? ", errors: #{failed}" : ''}"
    )

    fitness
  end

  def description
    "ansys (MAPDL: #{@workers} processes x #{@np} thread(s))"
  end

  # Metrics of the last run for a specific point (nil when the run failed).
  def metrics_for(values)
    @records[cache_key(values)]
  end

  def metrics_records
    @records.values
  end

  def self.detect_exe
    from_env = ENV['ANSYS_MAPDL_EXE']
    return from_env if from_env && File.exist?(from_env)

    program_files = (ENV['ProgramFiles'] || 'C:/Program Files').tr('\\', '/')
    pattern = File.join(program_files, 'ANSYS Inc', '*', 'ansys', 'bin', 'winx64', 'MAPDL[0-9]*.exe')
    found = Dir.glob(pattern).sort.last
    return found.tr('\\', '/') if found

    raise ArgumentError,
          'MAPDL.exe not found; set solver.ansys.ansys_exe or the ANSYS_MAPDL_EXE environment variable'
  end

  private

  def validate_template!
    missing = @names.reject { |name| template_assigns?(name) }
    return if missing.empty?

    raise ArgumentError,
          "parameters not found in template #{@template_path}: #{missing.join(', ')}"
  end

  def template_assigns?(name)
    @template.each_line.any? do |line|
      code = strip_newline(line)
      bang = code.index('!')
      code = code[0...bang] if bang
      key, eq, = code.partition('=')
      eq == '=' && utf8(key.strip) == name
    end
  end

  # Labels can be renamed freely, so a typo in the configuration would only show
  # up as failed runs much later; warn about it as early as possible.
  def warn_about_unknown_metric_labels
    missing = reported_metrics.reject { |name| template_mentions_metric?(name) }
    return if missing.empty?

    @logger.log("ANSYS: warning - the template has no labels #{missing.join(', ')}; " \
                'check solver.ansys.objective.metric, constraints and metrics')
  end

  def template_mentions_metric?(name)
    @template.downcase.include?("#{name.downcase}=".b)
  end

  def parse_objective_metric(objective)
    name = objective['metric'].to_s.strip
    name.empty? ? DEFAULT_OBJECTIVE_METRIC : name
  end

  def parse_objective_direction(objective)
    raw = objective['direction'].to_s.strip.downcase
    return DEFAULT_OBJECTIVE_DIRECTION if raw.empty?

    DIRECTIONS.fetch(raw) do
      raise ArgumentError,
            "solver.ansys.objective.direction = #{objective['direction'].inspect}: " \
            'expected "maximize" or "minimize"'
    end
  end

  def parse_constraints(objective)
    reject_legacy_objective!(objective)

    items = objective['constraints']
    return [] if items.nil?

    raise ArgumentError, 'solver.ansys.objective.constraints must be an array' unless items.is_a?(Array)

    items.map { |item| build_constraint(item) }
  end

  # The old `fr1_bounds` + `fr1_penalty` pair is gone; silently ignoring it would
  # drop the constraint and change the objective without any sign of a problem.
  def reject_legacy_objective!(objective)
    legacy = %w[fr1_bounds fr1_penalty].select { |key| objective.key?(key) }
    return if legacy.empty?

    raise ArgumentError,
          "solver.ansys.objective.#{legacy.first} is no longer supported; " \
          'declare constraints in solver.ansys.objective.constraints ' \
          '(e.g. [{"metric": "FR1", "bounds": [150.0, 1000.0], "penalty": 20.0}])'
  end

  def build_constraint(item)
    unless item.is_a?(Hash)
      raise ArgumentError, 'solver.ansys.objective.constraints entries must be objects'
    end

    metric = item['metric'].to_s.strip
    raise ArgumentError, 'constraint has no metric' if metric.empty?

    bounds = item['bounds']
    unless bounds.is_a?(Array) && bounds.length == 2
      raise ArgumentError, "constraint #{metric}: bounds must be an array [lo, hi]"
    end

    lo, hi = bounds.map { |value| value.nil? ? nil : value.to_f }
    raise ArgumentError, "constraint #{metric}: at least one bound is required" if lo.nil? && hi.nil?

    penalty = (item['penalty'].nil? ? DEFAULT_CONSTRAINT_PENALTY : item['penalty']).to_f
    raise ArgumentError, "constraint #{metric}: penalty cannot be negative" if penalty.negative?

    { metric: metric, lo: lo, hi: hi, penalty: penalty }
  end

  def detect_result_file(template)
    template.each_line do |line|
      body = strip_newline(line)
      bang = body.index('!')
      body = body[0...bang] if bang
      name, eq, rest = body.partition('=')
      next unless eq == '=' && utf8(name.strip) == 'F_R'

      value = rest.strip.delete("'\"")
      return "#{value}.res" unless value.empty?
    end

    raise ArgumentError, 'could not determine the result file name (F_R) in the template'
  end

  def run_batch(candidates)
    results = Array.new(candidates.size)
    queue = Queue.new
    candidates.each_with_index { |candidate, index| queue << [index, candidate] }

    worker_count = [@workers, candidates.size].min
    threads = Array.new(worker_count) do |slot_index|
      Thread.new do
        slot = slot_dir(slot_index)
        loop do
          index, candidate = begin
            queue.pop(true)
          rescue ThreadError
            break
          end

          results[index] = run_one(slot, candidate)
        end
      end
    end
    threads.each(&:join)

    results
  end

  def slot_dir(index)
    dir = File.join(@work_root, "slot_#{index + 1}")
    FileUtils.mkdir_p(dir)
    dir
  end

  def run_one(slot, candidate, attempt: 1)
    values = @names.zip(candidate).to_h
    run_id = next_run_id
    # Every run uses its own directory: MAPDL keeps the input file open, and
    # rewriting run.inp in a busy slot results in EACCES.
    dir = File.join(slot, "run_#{run_id}")
    FileUtils.mkdir_p(dir)
    input_name = 'run.inp'
    File.binwrite(File.join(dir, input_name), substitute(@template, values))

    started = Time.now
    executed = execute(dir, input_name)
    elapsed = Time.now - started

    parsed = executed ? parse_result(File.join(dir, @result_file)) : nil
    cleanup_run_dir(dir)

    metrics = parsed && select_metrics(parsed)
    missing = metrics.nil? ? [] : required_metrics.reject { |name| metric_value(metrics, name) }

    record = {
      run_id: run_id,
      values: candidate,
      elapsed: elapsed,
      ok: !metrics.nil? && missing.empty?
    }

    if record[:ok]
      record[:metrics] = metrics
      record[:feasible] = feasible?(metrics)
      record[:fitness] = fitness_for(metrics)
      @records[cache_key(candidate)] = record
      return record
    end

    unless missing.empty?
      @logger.log("ANSYS: run_id=#{run_id} result is missing metrics #{missing.join(', ')} " \
                  "(found: #{parsed.keys.join(', ')})")
    end

    if attempt < MAX_ATTEMPTS
      @logger.log("ANSYS: retrying run_id=#{run_id} (attempt #{attempt + 1})")
      return run_one(slot, candidate, attempt: attempt + 1)
    end

    record[:fitness] = Float::INFINITY
    record[:feasible] = false
    @records[cache_key(candidate)] = record
    @logger.log("ANSYS: run produced no result (#{dir}), run_id=#{run_id}")
    record
  end

  def next_run_id
    @run_id_mutex.synchronize { @run_counter += 1 }
  end

  def execute(dir, input_name)
    args = [@exe, '-b', '-np', @np.to_s, '-j', 'run', '-i', input_name, '-o', 'run.out']
    env = @license_file ? { 'ANSYSLMD_LICENSE_FILE' => @license_file } : {}
    pid = Process.spawn(env, *args, chdir: dir, out: File::NULL, err: File::NULL)
    deadline = Time.now + @timeout

    loop do
      _, status = Process.waitpid2(pid, Process::WNOHANG)
      return status.success? if status

      if Time.now > deadline
        @logger.log("ANSYS: timeout of #{@timeout} s exceeded, process stopped (#{dir})")
        terminate(pid)
        return false
      end

      sleep 0.2
    end
  rescue SystemCallError => e
    @logger.log("ANSYS: failed to start MAPDL: #{e.message}")
    false
  end

  def terminate(pid)
    if Gem.win_platform?
      system('taskkill', '/PID', pid.to_s, '/T', '/F', out: File::NULL, err: File::NULL)
    else
      Process.kill('KILL', pid)
    end
  rescue SystemCallError
    nil
  ensure
    reap(pid)
  end

  # Wait for the killed process to finish, otherwise its files stay
  # locked and the next run in the same directory gets EACCES.
  def reap(pid)
    50.times do
      return if Process.waitpid(pid, Process::WNOHANG)

      sleep 0.1
    end
  rescue SystemCallError
    nil
  end

  # Every `LABEL= value` pair of the result file, including the `|LABEL|= value`
  # form. Labels keep the spelling used by the APDL code; matching against the
  # configuration is case-insensitive. Returns nil when nothing was written.
  def parse_result(path)
    return nil unless File.exist?(path)

    text = File.binread(path).force_encoding('UTF-8').scrub
    parsed = {}
    text.each_line do |line|
      line.scan(METRIC_PATTERN) do |name, value|
        parsed[name] ||= value.tr('dD', 'eE').to_f
      end
    end

    parsed.empty? ? nil : parsed
  end

  # Keeps the labels the configuration is interested in, so parameter echoes of
  # the template do not leak into the CSV and the results JSON.
  def select_metrics(parsed)
    reported_metrics.each_with_object({}) do |name, memo|
      key = parsed.keys.find { |parsed_name| parsed_name.casecmp?(name) }
      memo[key] = parsed[key] if key
    end
  end

  # Objective: the configured metric, maximized or minimized. Constraint
  # violations are penalized softly so the search does not lose its gradient
  # on infeasible points.
  def fitness_for(metrics)
    score = metric_value(metrics, @objective_metric)
    score = -score if @objective_direction == :maximize
    score / constraint_factor(metrics)
  end

  def feasible?(metrics)
    @constraints.all? { |constraint| relative_violation(metrics, constraint).zero? }
  end

  def constraint_factor(metrics)
    @constraints.reduce(1.0) do |factor, constraint|
      factor * (1.0 + constraint[:penalty] * relative_violation(metrics, constraint))
    end
  end

  def relative_violation(metrics, constraint)
    value = metric_value(metrics, constraint[:metric])
    return 0.0 if value.nil?

    lo = constraint[:lo]
    hi = constraint[:hi]
    if hi && value > hi
      (value - hi) / hi.to_f
    elsif lo && value < lo
      (lo - value) / lo.to_f
    else
      0.0
    end
  end

  def cleanup_run_dir(dir)
    return if @keep_artifacts

    safe_delete_tree(dir)
  end

  def safe_delete_tree(dir)
    FileUtils.rm_rf(dir)
  rescue SystemCallError
    nil
  end

  def append_metrics(records)
    return if @metrics_path.nil? || @metrics_path.to_s.empty?

    FileUtils.mkdir_p(File.dirname(@metrics_path))
    new_file = !File.exist?(@metrics_path) || File.zero?(@metrics_path)
    metric_columns = reported_metrics

    CSV.open(@metrics_path, 'ab') do |csv|
      if new_file
        csv << %w[run_id timestamp elapsed_s ok] + @names +
               metric_columns.map(&:downcase) + %w[feasible fitness]
      end

      records.each do |record|
        csv << [record[:run_id], Time.now.strftime('%Y-%m-%d %H:%M:%S'),
                record[:elapsed].round(3), record[:ok] ? 1 : 0] +
               record[:values].map { |value| format('%.10e', value) } +
               metric_columns.map { |name| metric_value(record[:metrics], name)&.round(12) } +
               [record[:feasible] ? 1 : 0, record[:fitness].to_f.round(12)]
      end
    end
  end

  def cache_key(values)
    values.map { |value| value.round(12) }.join('_')
  end

  # Substitution of values into the APDL assignment lines. Works on bytes:
  # the template is read as binary data, so regular expressions over the text
  # are not used.
  def substitute(template, values)
    normalized = values.each_with_object({}) do |(key, value), memo|
      memo[utf8(key.to_s)] = value
    end

    template.each_line.map { |line| replace_parameter(line, normalized) }.join
  end

  def replace_parameter(line, values)
    newline = ''
    body = line
    if body.end_with?("\n")
      body = body.chomp
      newline = "\n"
      if body.end_with?("\r")
        body = body[0...-1]
        newline = "\r\n"
      end
    end

    bang = body.index('!')
    code = bang ? body[0...bang] : body
    name, eq, _rest = code.partition('=')
    return line unless eq == '='

    key = utf8(name.strip)
    return line unless values.key?(key)

    rebuilt = "#{key}=#{format('%.10e', values[key].to_f)}"
    rebuilt += " #{body[bang..]}" if bang
    rebuilt + newline
  end

  def strip_newline(line)
    line.end_with?("\n") ? line.chomp : line
  end

  def utf8(string)
    string.dup.force_encoding('UTF-8')
  end
end
