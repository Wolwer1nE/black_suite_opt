#!/usr/bin/env ruby
# frozen_string_literal: true

# Параметрическая оптимизация модели ANSYS MAPDL.
#
#   ruby ansys_optimization.rb config_ansys_trimorph.json
#   ruby ansys_optimization.rb config_ansys_trimorph.json --method gradient
#   ruby ansys_optimization.rb config_ansys_trimorph.json --workers 4 --np 1
#
# Прямая задача считается пакетным запуском `MAPDL -b` по APDL-шаблону:
# значения параметров подставляются в строки присваивания шаблона, готовый
# входной файл считается в отдельном каталоге, результат читается из файла,
# который формирует сам APDL-код.

require 'fileutils'
require 'json'
require_relative 'src/cli_options'
require_relative 'src/optimization_config'
require_relative 'src/optimization/optimizer_factory'
require_relative 'src/solvers/solver_factory'
require_relative 'src/utils'

def main
  cli = CliOptions.new(ARGV, ansys: true, default_config: 'config_ansys_trimorph.json')
  config = OptimizationConfig.from_hash(cli.load)

  print_summary(config, cli.config_file)

  solver = SolverFactory.build(config)
  optimizer = OptimizerFactory.build(config, solver: solver)
  best = optimizer.optimize

  print_best(config, solver, best)
  save_results(config, solver, optimizer, best)
rescue StandardError => e
  warn "Ошибка: #{e.message}"
  warn e.backtrace.join("\n")
  exit 1
end

def print_summary(config, config_file)
  options = config.ansys_options
  objective = options['objective'] || {}

  puts '=' * 64
  puts "Конфигурация: #{File.basename(config_file)}"
  puts "Старт:        #{Time.now.strftime('%Y-%m-%d %H:%M:%S')}"
  puts '=' * 64
  puts 'Решатель:     ANSYS MAPDL'
  puts "Шаблон:       #{options['template']}"
  puts "Процессов:    #{options['workers'] || 1} (workers)"
  puts "Потоков:      #{options['np'] || 1} на процесс (np)"
  puts "Допуск FR1:   #{format_bounds(objective['fr1_bounds'])}"
  puts
  puts "Метод:        #{config.optimizer_method}"
  puts "  поколений:  #{config.max_generations}"
  puts "  популяция:  #{config.create_genetic_strategy.population_size}"
  puts
  puts 'Варьируемые параметры:'
  config.parameter_names.each_with_index do |name, index|
    puts format('  %-12s [%.6g, %.6g]', name, config.parameter_mins[index], config.parameter_maxs[index])
  end
  puts '=' * 64
  puts
end

def format_bounds(bounds)
  return 'нет' if bounds.nil?

  "[#{bounds[0]}, #{bounds[1]}] Гц"
end

def print_best(config, solver, best)
  metrics = solver.metrics_for(best.values) || {}

  puts
  puts '=' * 64
  puts 'Лучший проект'
  puts '=' * 64
  config.parameter_names.each_with_index do |name, index|
    puts format('  %-12s = %.6g', name, best.values[index])
  end
  puts format('  FR1          = %.2f Гц', metrics[:fr1]) if metrics[:fr1]
  puts format('  |UZMAX|      = %.5e м', metrics[:uzmax]) if metrics[:uzmax]
  puts format('  fitness      = %.6e', best.fitness)
  puts format('  ограничения  = %s', metrics[:feasible] ? 'выполнены' : 'НАРУШЕНЫ')
  puts '=' * 64
end

def save_results(config, solver, optimizer, best)
  records = solver.metrics_records.sort_by { |record| record[:run_id] || 0 }
  best_metrics = solver.metrics_for(best.values) || {}

  payload = {
    timestamp: Time.now.strftime('%Y-%m-%d %H:%M:%S'),
    solver: config.solver_type,
    method: config.optimizer_method,
    template: config.ansys_options['template'],
    objective: config.ansys_options['objective'],
    parameters: {
      names: config.parameter_names,
      mins: config.parameter_mins,
      maxs: config.parameter_maxs
    },
    total_evaluations: optimizer.total_evaluations,
    best: {
      values: config.parameter_names.zip(best.values).to_h,
      fitness: best.fitness,
      fr1: best_metrics[:fr1],
      uzmax: best_metrics[:uzmax]
    },
    best_fitness_history: optimizer.best_fitness_history,
    evaluations: records.map do |record|
      {
        run_id: record[:run_id],
        values: config.parameter_names.zip(record[:values]).to_h,
        fr1: record[:fr1],
        uzmax: record[:uzmax],
        feasible: record[:feasible],
        fitness: record[:fitness]
      }
    end
  }

  path = config.output['results_file'] || 'ansys_results.json'
  directory = File.dirname(path)
  FileUtils.mkdir_p(directory) unless directory == '.'
  File.write(path, JSON.pretty_generate(Utils.json_safe(payload)))
  puts "Результаты сохранены: #{path}"
  puts "Журнал расчётов:   #{config.ansys_options['metrics_csv']}" if config.ansys_options['metrics_csv']
end

main
