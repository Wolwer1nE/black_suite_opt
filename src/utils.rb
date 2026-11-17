require 'fileutils'
require 'tmpdir'
module Utils
  def setup_clones(file_path, count)
    temp_dirs = []
    count.times do
      dir = Dir.mktmpdir
      FileUtils.cp(file_path, dir)
      temp_dirs << dir
    end
    temp_dirs
  end

  # JSON cannot serialize NaN/Infinity, while the fitness of unevaluated points
  # is Float::INFINITY. Such values are replaced with nil.
  def self.json_safe(value)
    case value
    when Float
      value.finite? ? value : nil
    when Hash
      value.each_with_object({}) { |(key, item), memo| memo[key] = json_safe(item) }
    when Array
      value.map { |item| json_safe(item) }
    else
      value
    end
  end
end