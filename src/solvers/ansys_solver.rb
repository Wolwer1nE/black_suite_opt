# frozen_string_literal: true

require 'fileutils'
require 'csv'
require_relative 'solver'
require_relative '../simple_logger'

# Решатель на базе ANSYS MAPDL в пакетном режиме (-b).
#
# Работает по тому же файловому протоколу, что и COMSOL-решатель, но вместо
# .mph использует APDL-шаблон: значения параметров подставляются в строки
# присваивания (`HPIEZO=2e-3` и т.п.), затем модель считается в отдельной
# рабочей директории. Результаты (FR1, UZMAX) читаются из файла, который
# формирует сам APDL-код через `/OUTPUT,F_R,res`.
#
# Несколько экземпляров MAPDL запускаются параллельно, каждый в своём слоте:
# параметр `workers` задаёт число одновременных процессов, `np` — число
# вычислительных потоков внутри каждого процесса (ключ `-np`).
class AnsysSolver < Solver
  DEFAULT_TIMEOUT = 300
  MAX_ATTEMPTS = 2

  attr_reader :metrics_path

  def initialize(config, logger: SimpleLogger.new)
    @config = config
    @logger = logger
    @options = config.ansys_options
    @names = config.parameter_names

    @template_path = @options['template'] ||
                     raise(ArgumentError, "Не задан solver.ansys.template в конфигурации")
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

    @template = File.binread(@template_path)
    @result_file ||= detect_result_file(@template)
    @records = {}
    @run_counter = 0
    @run_id_mutex = Mutex.new

    FileUtils.mkdir_p(@work_root)
    validate_template!
  end

  def evaluate_batch(candidates)
    return [] if candidates.empty?

    started = Time.now
    chunk_size = [@workers * 4, 1].max
    fitness = []
    failed = 0

    # Крупные батчи (сотни точек) режутся на куски: метрики пишутся после
    # каждого куска, поэтому один зависший расчёт не обнуляет весь прогресс.
    candidates.each_slice(chunk_size) do |slice|
      records = run_batch(slice)
      append_metrics(records)
      failed += records.count { |record| !record[:ok] }
      fitness.concat(records.map { |record| record[:fitness] })
    end

    @logger.log(
      "ANSYS: #{candidates.size} точек за #{(Time.now - started).round(1)} с" \
      "#{failed.positive? ? ", ошибок: #{failed}" : ''}"
    )

    fitness
  end

  def description
    "ansys (MAPDL: #{@workers} процессов × #{@np} поток(ов))"
  end

  # Метрики последнего расчёта конкретной точки (FR1, UZMAX, ...).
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
          'не найден MAPDL.exe; укажите путь в solver.ansys.ansys_exe или в переменной ANSYS_MAPDL_EXE'
  end

  private

  def validate_template!
    missing = @names.reject { |name| template_assigns?(name) }
    return if missing.empty?

    raise ArgumentError,
          "в шаблоне #{@template_path} не найдены параметры: #{missing.join(', ')}"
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

    raise ArgumentError, 'не удалось определить имя файла результатов (F_R) в шаблоне'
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
    # Каждый расчёт — в своей каталоге: MAPDL держит входной файл открытым, и
    # перезапись run.inp в занятом слоте даёт EACCES.
    dir = File.join(slot, "run_#{run_id}")
    FileUtils.mkdir_p(dir)
    input_name = 'run.inp'
    File.binwrite(File.join(dir, input_name), substitute(@template, values))

    started = Time.now
    executed = execute(dir, input_name)
    elapsed = Time.now - started

    metrics = executed ? parse_result(File.join(dir, @result_file)) : nil
    cleanup_run_dir(dir)

    record = {
      run_id: run_id,
      values: candidate,
      elapsed: elapsed,
      ok: !metrics.nil?
    }

    if metrics
      record[:fitness] = fitness_for(metrics)
      record.merge!(metrics)
      @records[cache_key(candidate)] = record
      return record
    end

    if attempt < MAX_ATTEMPTS
      @logger.log("ANSYS: повтор расчёта run_id=#{run_id} (попытка #{attempt + 1})")
      return run_one(slot, candidate, attempt: attempt + 1)
    end

    record[:fitness] = Float::INFINITY
    @records[cache_key(candidate)] = record
    @logger.log("ANSYS: расчёт не дал результата (#{dir}), run_id=#{run_id}")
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
        @logger.log("ANSYS: превышен таймаут #{@timeout} с, процесс остановлен (#{dir})")
        terminate(pid)
        return false
      end

      sleep 0.2
    end
  rescue SystemCallError => e
    @logger.log("ANSYS: не удалось запустить MAPDL: #{e.message}")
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

  # Дожидаемся завершения убитого процесса, иначе его файлы остаются
  # заблокированными и следующий расчёт в том же каталоге получит EACCES.
  def reap(pid)
    50.times do
      return if Process.waitpid(pid, Process::WNOHANG)

      sleep 0.1
    end
  rescue SystemCallError
    nil
  end

  def parse_result(path)
    return nil unless File.exist?(path)

    text = File.binread(path).force_encoding('UTF-8').scrub
    fr1 = text[/FR1\s*=\s*([-+0-9.eE]+)/, 1]
    uzmax = text[/\|UZMAX\|\s*=\s*([-+0-9.eE]+)/, 1]
    return nil unless fr1 && uzmax

    {
      fr1: fr1.to_f,
      uzmax: uzmax.to_f,
      re_uzmax: text[/ReUZMAX\s*=\s*([-+0-9.eE]+)/, 1]&.to_f,
      im_uzmax: text[/ImUZMAX\s*=\s*([-+0-9.eE]+)/, 1]&.to_f
    }
  end

  # Целевая функция: максимум |UZMAX| при (опциональном) ограничении
  # FR1 ∈ [lo, hi]. Нарушение ограничения штрафуется мягко, чтобы поиск
  # не терял градиент на недопустимых точках.
  def fitness_for(metrics)
    score = metrics[:uzmax]
    lo, hi = @objective['fr1_bounds']
    penalty = (@objective['fr1_penalty'] || 20.0).to_f

    violation = fr1_violation(metrics[:fr1], lo, hi)
    metrics[:feasible] = violation.zero?
    -score / (1.0 + penalty * violation)
  end

  def fr1_violation(fr1, lo, hi)
    return 0.0 if fr1.nil? || (lo.nil? && hi.nil?)

    if hi && fr1 > hi
      (fr1 - hi) / hi.to_f
    elsif lo && fr1 < lo
      (lo - fr1) / lo.to_f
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

    CSV.open(@metrics_path, 'ab') do |csv|
      if new_file
        csv << %w[run_id timestamp elapsed_s ok] + @names +
               %w[fr1_hz uzmax_m re_uzmax_m im_uzmax_m feasible fitness]
      end

      records.each do |record|
        csv << [record[:run_id], Time.now.strftime('%Y-%m-%d %H:%M:%S'),
                record[:elapsed].round(3), record[:ok] ? 1 : 0] +
               record[:values].map { |value| format('%.10e', value) } +
               [record[:fr1]&.round(4), record[:uzmax]&.round(12),
                record[:re_uzmax]&.round(12), record[:im_uzmax]&.round(12),
                record[:feasible] ? 1 : 0, record[:fitness].to_f.round(12)]
      end
    end
  end

  def cache_key(values)
    values.map { |value| value.round(12) }.join('_')
  end

  # Подстановка значений в строки присваивания APDL. Работает по байтам:
  # шаблон хранится в cp1251 (русские комментарии), поэтому регулярные
  # выражения по тексту не используются.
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
