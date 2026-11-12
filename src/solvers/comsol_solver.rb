# frozen_string_literal: true

require 'fileutils'
require_relative 'solver'
require_relative '../problem'
require_relative '../runner'
require_relative '../simple_logger'

# Решатель на базе внешнего COMSOL через файловый протокол `comsolbatch`.
# Повторяет прежнее поведение оптимизаторов (параметрический файл -> запуск ->
# чтение выходного файла), но вынесен в отдельный класс.
class ComsolSolver < Solver
  def initialize(config, output_file: 'solver_out.txt', logger: SimpleLogger.new)
    @config = config
    @logger = logger
    @output_file = output_file
    @runner = ComsolRunner.new(config.comsol_file, config.work_dir, 0, output_file)

    FileUtils.mkdir_p(config.work_dir)
    check_model!
  end

  # Ошибка в имени модели обнаруживается до первого запуска, а не как
  # бесконечный fitness после неудачного вызова comsolbatch.
  def check_model!
    path = File.join(@config.work_dir, @config.comsol_file)
    return if File.exist?(path)

    raise ArgumentError,
          "файл модели COMSOL не найден: #{path} " \
          '(укажите путь в comsol.file и comsol.work_dir)'
  end

  def evaluate_batch(candidates)
    return [] if candidates.empty?

    param_file = write_parameter_file(candidates)

    begin
      @logger.log("Запуск COMSOL для #{candidates.size} точек...")
      Problem.new.solve_problem(
        @config.method_call,
        @runner,
        param_file,
        silent_mode: @config.silent_output?
      )
      read_results(candidates.size)
    rescue StandardError => e
      @logger.log("Ошибка COMSOL: #{e.message}")
      Array.new(candidates.size, Float::INFINITY)
    ensure
      cleanup(param_file)
    end
  end

  def description
    'comsol'
  end

  private

  def write_parameter_file(candidates)
    path = File.join(@config.work_dir, 'batch_params.txt')

    File.open(path, 'w') do |file|
      file.puts @config.parameter_names.join(' ')
      candidates.each do |candidate|
        file.puts candidate.map { |value| format('%.8f', value) }.join(' ')
      end
    end

    File.basename(path)
  end

  def read_results(expected_count)
    output_path = File.join(@config.work_dir, @output_file)
    return Array.new(expected_count, Float::INFINITY) unless File.exist?(output_path)

    results = File.readlines(output_path).map { |line| line.strip.split.last.to_f }
    results = results.first(expected_count) if results.size > expected_count

    while results.size < expected_count
      results << Float::INFINITY
    end

    results
  end

  def cleanup(param_file)
    [File.join(@config.work_dir, param_file), File.join(@config.work_dir, @output_file)].each do |path|
      File.delete(path) if File.exist?(path)
    end
  rescue StandardError => e
    @logger.log("Предупреждение: не удалось очистить временные файлы: #{e.message}")
  end
end
