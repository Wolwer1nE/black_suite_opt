# frozen_string_literal: true

require_relative 'comsol_solver'
require_relative 'ansys_solver'
require_relative '../simple_logger'

# Forward-problem solver factory. By default (no `solver` section, or
# `"type": "comsol"`) it returns the COMSOL solver; with `"type": "ansys"` -
# the solver built on ANSYS MAPDL.
class SolverFactory
  def self.build(config, output_file: 'solver_out.txt', logger: SimpleLogger.new)
    case config.solver_type
    when 'ansys'
      AnsysSolver.new(config, logger: logger)
    when 'comsol', nil
      ComsolSolver.new(config, output_file: output_file, logger: logger)
    else
      raise ArgumentError,
            "unknown solver type: #{config.solver_type.inspect} " \
            '(supported: "comsol" and "ansys")'
    end
  end
end
