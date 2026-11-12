# frozen_string_literal: true

require_relative 'comsol_solver'
require_relative 'ansys_solver'
require_relative '../simple_logger'

# Фабрика решателей прямой задачи. По умолчанию (без секции `solver` или с
# `"type": "comsol"`) возвращает COMSOL-решатель; при `"type": "ansys"` —
# решатель на базе ANSYS MAPDL.
class SolverFactory
  def self.build(config, output_file: 'solver_out.txt', logger: SimpleLogger.new)
    case config.solver_type
    when 'ansys'
      AnsysSolver.new(config, logger: logger)
    when 'comsol', nil
      ComsolSolver.new(config, output_file: output_file, logger: logger)
    else
      raise ArgumentError,
            "Неизвестный тип решателя: #{config.solver_type.inspect} " \
            '(поддерживаются "comsol" и "ansys")'
    end
  end
end
