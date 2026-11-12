#!/usr/bin/env ruby
# frozen_string_literal: true

# Параметрическая оптимизация модели COMSOL.
#
#   ruby comsol_optimization.rb config_comsol_example.json
#   ruby comsol_optimization.rb config_comsol_example.json --method gradient
#
# Прямая задача считается внешним процессом `comsolbatch`, который запускает
# модель `.mph` с файлом параметров. Модель должна содержать метод
# (`method_call`), возвращающий значение целевой функции.

require 'fileutils'
require 'json'
require_relative 'src/cli_options'
require_relative 'src/optimization_config'
require_relative 'src/optimization/optimizer_factory'
require_relative 'src/utils'

def main
  cli = CliOptions.new(ARGV, ansys: false, default_config: 'config_comsol_example.json')
  config = OptimizationConfig.from_hash(cli.load)

  print_summary(config, cli.config_file)

  optimizer = OptimizerFactory.build(config)
  best = optimizer.optimize

  print_best(config, best)
  save_results(config, optimizer, best)
rescue StandardError => e
  warn "Ошибка: #{e.message}"
  warn e.backtrace.join("\n")
  exit 1
end

def print_summary(config, config_file)
  puts '=' * 64
  puts "Конфигурация: #{File.basename(config_file)}"
  puts "Старт:        #{Time.now.strftime('%Y-%m-%d %H:%M:%S')}"
  puts '=' * 64
  puts 'Решатель:     COMSOL (comsolbatch)'
  puts "Модель:       #{config.comsol_file}"
  puts "Метод в .mph: #{config.method_call}"
  puts "Каталог:      #{config.work_dir}"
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

def print_best(config, best)
  puts
  puts '=' * 64
  puts 'Лучший проект'
  puts '=' * 64
  config.parameter_names.each_with_index do |name, index|
    puts format('  %-12s = %.8g', name, best.values[index])
  end
  puts format('  fitness      = %.6e', best.fitness)
  puts '=' * 64
end

def save_results(config, optimizer, best)
  payload = {
    timestamp: Time.now.strftime('%Y-%m-%d %H:%M:%S'),
    solver: config.solver_type,
    method: config.optimizer_method,
    model: config.comsol_file,
    method_call: config.method_call,
    parameters: {
      names: config.parameter_names,
      mins: config.parameter_mins,
      maxs: config.parameter_maxs
    },
    total_evaluations: optimizer.total_evaluations,
    best: {
      values: config.parameter_names.zip(best.values).to_h,
      fitness: best.fitness
    },
    best_fitness_history: optimizer.best_fitness_history,
    evaluations: evaluations(config, optimizer)
  }

  write_json(config.output['results_file'] || 'comsol_results.json', payload)
end

# Журнал оцененных точек есть только у алгоритмов с кэшем (GA, hybrid_ai).
def evaluations(config, optimizer)
  return [] unless optimizer.respond_to?(:cache) && optimizer.cache

  optimizer.cache.map do |_key, entry|
    {
      values: config.parameter_names.zip(entry[:values]).to_h,
      fitness: entry[:fitness]
    }
  end
end

def write_json(path, payload)
  directory = File.dirname(path)
  FileUtils.mkdir_p(directory) unless directory == '.'
  File.write(path, JSON.pretty_generate(Utils.json_safe(payload)))
  puts "Результаты сохранены: #{path}"
end

main
