#!/usr/bin/env ruby
# frozen_string_literal: true

# Parametric optimization of a COMSOL model.
#
#   ruby comsol_optimization.rb config_comsol_example.json
#   ruby comsol_optimization.rb config_comsol_example.json --method gradient
#
# The forward problem is solved by an external `comsolbatch` process that runs
# the `.mph` model with a parameter file. The model must expose a method
# (`method_call`) returning the objective function value.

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
  warn "Error: #{e.message}"
  warn e.backtrace.join("\n")
  exit 1
end

def print_summary(config, config_file)
  puts '=' * 64
  puts "Configuration: #{File.basename(config_file)}"
  puts "Started:       #{Time.now.strftime('%Y-%m-%d %H:%M:%S')}"
  puts '=' * 64
  puts 'Solver:        COMSOL (comsolbatch)'
  puts "Model:         #{config.comsol_file}"
  puts ".mph method:   #{config.method_call}"
  puts "Work dir:      #{config.work_dir}"
  puts
  puts "Method:        #{config.optimizer_method}"
  puts "  generations: #{config.max_generations}"
  puts "  population:  #{config.create_genetic_strategy.population_size}"
  puts
  puts 'Design variables:'
  config.parameter_names.each_with_index do |name, index|
    puts format('  %-12s [%.6g, %.6g]', name, config.parameter_mins[index], config.parameter_maxs[index])
  end
  puts '=' * 64
  puts
end

def print_best(config, best)
  puts
  puts '=' * 64
  puts 'Best design'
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

# Only algorithms with a cache (genetic, ga_gd) keep a log of evaluated points.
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
  puts "Results saved: #{path}"
end

main
