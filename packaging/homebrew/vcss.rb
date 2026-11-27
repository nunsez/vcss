class Vcss < Formula
  desc "CSS preprocessor with variables, conditionals, loops and mixins"
  homepage "https://github.com/vcss-lang/vcss"
  version "0.1.0"
  on_macos do
    url "https://example.com/vcss-#{version}-macos.tar.gz"
  end
  on_linux do
    url "https://example.com/vcss-#{version}-linux.tar.gz"
  end
  def install
    bin.install "vcss"
  end
end
