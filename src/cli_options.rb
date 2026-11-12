# frozen_string_literal: true

require 'json'
require 'optparse'

# Разбор аргументов командной строки и наложение их на JSON-конфигурацию.
#
# Общий класс для обеих точек входа: `comsol_optimization.rb` и
# `ansys_optimization.rb`. Параметры, заданные в командной строке, имеют
# приоритет над значениями в файле конфигурации.
class CliOptions
  METHODS = %w[genetic gradient ga_gd hybrid_ai].freeze

  attr_reader :config_file

  # @param argv [Array<String>] аргументы командной строки (без имени программы)
  # @param ansys [Boolean] включить опции, специфичные для ANSYS
  # @param default_config [String] конфигурация по умолчанию
  def initialize(argv, ansys: false, default_config: nil)
    @ansys = ansys
    @default_config = default_config
    @overrides = {}
    @config_file = nil
    parse(argv)
  end

  # Читает JSON-конфигурацию и применяет переопределения из командной строки.
  # @return [Hash] готовые данные конфигурации
  def load
    unless File.exist?(@config_file)
      raise ArgumentError, "Файл конфигурации не найден: #{@config_file}"
    end

    data = JSON.parse(File.read(@config_file, encoding: 'bom|utf-8'))
    apply(data)
    data
  end

  private

  def parse(argv)
    OptionParser.new do |opts|
      opts.banner = banner
      define_common(opts)
      define_ansys(opts) if @ansys
      opts.on('-h', '--help', 'показать справку') do
        puts opts
        exit 0
      end
    end.parse!(argv)

    # Первый позиционный аргумент — путь к конфигурации (как и в оригинальном
    # вызове `ruby ansys_optimization.rb config.json`); флаг -c имеет приоритет.
    @config_file ||= argv.first
    @config_file ||= @default_config
  end

  def banner
    program = @ansys ? 'ansys_optimization.rb' : 'comsol_optimization.rb'
    "Использование: ruby #{program} [config.json] [опции]"
  end

  def define_common(opts)
    opts.on('-c', '--config FILE', 'файл конфигурации (JSON)') { |value| @config_file = value }
    opts.on('-m', '--method METHOD', "метод оптимизации: #{METHODS.join(', ')}") do |value|
      unless METHODS.include?(value)
        raise OptionParser::InvalidArgument, "#{value} (допустимо: #{METHODS.join(', ')})"
      end

      @overrides[:method] = value
    end
    opts.on('-g', '--generations N', Integer, 'число поколений / итераций поиска') do |value|
      @overrides[:generations] = value
    end
    opts.on('-p', '--population N', Integer, 'размер популяции') do |value|
      @overrides[:population] = value
    end
    opts.on('-o', '--out FILE', 'файл для сохранения результатов (JSON)') do |value|
      @overrides[:out] = value
    end
  end

  def define_ansys(opts)
    opts.on('-w', '--workers N', Integer,
            'число одновременных процессов MAPDL (по умолчанию из конфигурации)') do |value|
      @overrides[:workers] = value
    end
    opts.on('-t', '--np N', Integer,
            'число потоков внутри одного процесса MAPDL (ключ -np)') do |value|
      @overrides[:np] = value
    end
    opts.on('--template FILE', 'APDL-шаблон задачи (переопределяет конфигурацию)') do |value|
      @overrides[:template] = value
    end
    opts.on('--keep-artifacts', 'не удалять файлы расчёта (.rst, .full, .db, ...)') do
      @overrides[:keep_artifacts] = true
    end
  end

  def apply(data)
    apply_strategy(data)
    apply_solver(data) if @ansys
    apply_output(data)
  end

  def apply_strategy(data)
    strategy = (data['strategy'] ||= {})

    strategy['method'] = @overrides[:method] if @overrides[:method]
    if @overrides[:generations]
      strategy['max_generations'] = @overrides[:generations]
      strategy['gradient_iterations'] = @overrides[:generations]
    end
    strategy['population_size'] = @overrides[:population] if @overrides[:population]
  end

  def apply_solver(data)
    solver = (data['solver'] ||= {})
    solver['type'] = 'ansys'
    ansys = (solver['ansys'] ||= {})

    ansys['workers'] = @overrides[:workers] if @overrides[:workers]
    ansys['np'] = @overrides[:np] if @overrides[:np]
    ansys['template'] = @overrides[:template] if @overrides[:template]
    ansys['keep_artifacts'] = true if @overrides[:keep_artifacts]
  end

  def apply_output(data)
    output = (data['output'] ||= {})
    output['results_file'] = @overrides[:out] if @overrides[:out]
  end
end
