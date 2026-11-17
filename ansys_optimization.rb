#!/usr/bin/env ruby
# frozen_string_literal: true

# Parametric optimization of an ANSYS MAPDL model.
#
#   ruby ansys_optimization.rb config_ansys_trimorph.json
#   ruby ansys_optimization.rb config_ansys_trimorph.json --method gradient
#   ruby ansys_optimization.rb config_ansys_trimorph.json --workers 4 --np 1
#
# The forward problem is solved by a batch `MAPDL -b` run over an APDL template:
# parameter values are substituted into the template's assignment lines, the
# resulting input file is solved in a separate directory, and the result is read
# from the file written by the APDL code itself.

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

  solver = SolverFactory.build(config)
  print_summary(config, cli.config_file, solver)

  optimizer = OptimizerFactory.build(config, solver: solver)
  best = optimizer.optimize

  print_best(config, solver, best)
  save_results(config, solver, optimizer, best)
rescue StandardError => e
  warn "Error: #{e.message}"
  warn e.backtrace.join("\n")
  exit 1
end

def print_summary(config, config_file, solver)
  options = config.ansys_options

  puts '=' * 64
  puts "Configuration: #{File.basename(config_file)}"
  puts "Started:       #{Time.now.strftime('%Y-%m-%d %H:%M:%S')}"
  puts '=' * 64
  puts 'Solver:        ANSYS MAPDL'
  puts "Template:      #{options['template']}"
  puts "Processes:     #{options['workers'] || 1} (workers)"
  puts "Threads:       #{options['np'] || 1} per process (np)"
  puts "Objective:     #{solver.objective_metric} (#{direction_label(solver.objective_direction)})"
  solver.constraints.each { |constraint| puts "Constraint:    #{describe_constraint(constraint)}" }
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

def direction_label(direction)
  direction == :maximize ? 'maximized' : 'minimized'
end

def describe_constraint(constraint)
  "#{constraint[:metric]} in #{format_bounds(constraint[:lo], constraint[:hi])}, " \
    "penalty #{constraint[:penalty]}"
end

def format_bounds(lo, hi)
  lo = '-inf' if lo.nil?
  hi = '+inf' if hi.nil?
  "[#{lo}, #{hi}]"
end

def print_best(config, solver, best)
  record = solver.metrics_for(best.values)
  metrics = record && record[:metrics]

  puts
  puts '=' * 64
  puts 'Best design'
  puts '=' * 64
  config.parameter_names.each_with_index do |name, index|
    puts format('  %-12s = %.6g', name, best.values[index])
  end
  solver.reported_metrics.each do |name|
    value = solver.metric_value(metrics, name)
    next if value.nil?

    marker = name.casecmp?(solver.objective_metric) ? 'objective' : 'metric'
    puts format('  %-12s = %-14.6g (%s)', name, value, marker)
  end
  puts format('  fitness      = %.6e', best.fitness)
  puts format('  constraints  = %s', record && record[:feasible] ? 'satisfied' : 'VIOLATED')
  puts '=' * 64
end

def save_results(config, solver, optimizer, best)
  records = solver.metrics_records.sort_by { |record| record[:run_id] || 0 }
  best_record = solver.metrics_for(best.values) || {}

  payload = {
    timestamp: Time.now.strftime('%Y-%m-%d %H:%M:%S'),
    solver: config.solver_type,
    method: config.optimizer_method,
    template: config.ansys_options['template'],
    objective: {
      metric: solver.objective_metric,
      direction: solver.objective_direction.to_s,
      constraints: solver.constraints.map do |constraint|
        { metric: constraint[:metric], bounds: [constraint[:lo], constraint[:hi]],
          penalty: constraint[:penalty] }
      end
    },
    parameters: {
      names: config.parameter_names,
      mins: config.parameter_mins,
      maxs: config.parameter_maxs
    },
    total_evaluations: optimizer.total_evaluations,
    best: {
      values: config.parameter_names.zip(best.values).to_h,
      fitness: best.fitness,
      feasible: best_record[:feasible],
      metrics: metrics_payload(solver, best_record[:metrics])
    },
    best_fitness_history: optimizer.best_fitness_history,
    evaluations: records.map do |record|
      {
        run_id: record[:run_id],
        values: config.parameter_names.zip(record[:values]).to_h,
        feasible: record[:feasible],
        fitness: record[:fitness],
        metrics: metrics_payload(solver, record[:metrics])
      }
    end
  }

  path = config.output['results_file'] || 'ansys_results.json'
  directory = File.dirname(path)
  FileUtils.mkdir_p(directory) unless directory == '.'
  File.write(path, JSON.pretty_generate(Utils.json_safe(payload)))
  puts "Results saved:        #{path}"
  puts "Metrics log:          #{config.ansys_options['metrics_csv']}" if config.ansys_options['metrics_csv']
end

# Metrics keep the labels of the template, so custom names survive into the JSON.
def metrics_payload(solver, metrics)
  return nil if metrics.nil?

  solver.reported_metrics.each_with_object({}) do |name, memo|
    value = solver.metric_value(metrics, name)
    memo[name.downcase] = value unless value.nil?
  end
end

main
