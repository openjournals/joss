# Renders the small subset of LaTeX that appears in paper titles (e.g.
# "H$_3^+$", "$\mathcal{X}$-Armed Bandit", "An \textit{N}-body Integrator")
# as HTML for display, or as Unicode plain text for places that can't show
# markup (<title>, meta tags, feeds).
#
# No math engine is involved: unsupported LaTeX is left exactly as written,
# so a title is never rendered worse than its raw text.
module TitleFormatter
  # Pandoc's rule for inline math, which is also how the PDF title is built:
  # the opening $ must be followed by a non-space, the closing $ preceded by
  # a non-space and not followed by a digit. "costs $5 and $10" is not math.
  MATH = /(?<!\\)\$(?=\S)((?:\\.|[^$\\])+?)(?<=\S)\$(?!\d)/

  SUPERSCRIPTS = "0123456789+-=()ni".chars.zip("⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿⁱ".chars).to_h.freeze
  SUBSCRIPTS = "0123456789+-=()aeoxhklmnpstijruv".chars.zip("₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎ₐₑₒₓₕₖₗₘₙₚₛₜᵢⱼᵣᵤᵥ".chars).to_h.freeze
  CALLIGRAPHIC = ("A".."Z").zip("𝒜ℬ𝒞𝒟ℰℱ𝒢ℋℐ𝒥𝒦ℒℳ𝒩𝒪𝒫𝒬ℛ𝒮𝒯𝒰𝒱𝒲𝒳𝒴𝒵".chars).to_h.freeze

  SYMBOLS = {
    "alpha" => "α", "beta" => "β", "gamma" => "γ", "delta" => "δ", "epsilon" => "ϵ",
    "varepsilon" => "ε", "zeta" => "ζ", "eta" => "η", "theta" => "θ", "kappa" => "κ",
    "lambda" => "λ", "mu" => "μ", "nu" => "ν", "xi" => "ξ", "pi" => "π", "rho" => "ρ",
    "sigma" => "σ", "tau" => "τ", "phi" => "ϕ", "varphi" => "φ", "chi" => "χ",
    "psi" => "ψ", "omega" => "ω", "Gamma" => "Γ", "Delta" => "Δ", "Theta" => "Θ",
    "Lambda" => "Λ", "Xi" => "Ξ", "Pi" => "Π", "Sigma" => "Σ", "Phi" => "Φ",
    "Psi" => "Ψ", "Omega" => "Ω", "times" => "×", "cdot" => "·", "pm" => "±",
    "infty" => "∞", "partial" => "∂", "nabla" => "∇", "ell" => "ℓ", "to" => "→",
    "rightarrow" => "→", "leq" => "≤", "geq" => "≥", "neq" => "≠", "approx" => "≈",
    "sim" => "∼", "in" => "∈"
  }.freeze

  # \cmd{arg} font commands inside math: [html tag or nil, render arg as math?]
  MATH_FONTS = {
    "mathrm" => [nil, false], "text" => [nil, false], "textrm" => [nil, false],
    "operatorname" => [nil, false], "mathit" => ["i", false],
    "mathbf" => ["b", false], "textbf" => ["b", false]
  }.freeze

  # \cmd{arg} commands in ordinary title text
  TEXT_COMMANDS = {
    "textit" => "i", "emph" => "i", "textbf" => "b", "texttt" => nil, "textrm" => nil
  }.freeze

  module_function

  def html(title)
    render(title).map(&:first).join.html_safe
  end

  def plain(title)
    render(title).map(&:last).join
  end

  # [[html, plain], ...] for each text/math segment of the title
  def render(title)
    text = CGI.unescapeHTML(title.to_s)
    pieces = []
    last = 0
    text.scan(MATH) do
      match = Regexp.last_match
      pieces << render_text(text[last...match.begin(0)])
      pieces << (render_math(match[1]) || [h(match[0]), match[0]])
      last = match.end(0)
    end
    pieces << render_text(text[last..])
  end

  def h(str)
    ERB::Util.html_escape(str)
  end

  def render_text(str)
    html = +""
    plain = +""
    str.scan(/\\([a-zA-Z]+)\{([^{}]*)\}|\\([&_%#$])|\\|[^\\]+/) do
      match = Regexp.last_match
      if match[1] && TEXT_COMMANDS.key?(match[1])
        tag = TEXT_COMMANDS[match[1]]
        html << (tag ? "<#{tag}>#{h(match[2])}</#{tag}>" : h(match[2]))
        plain << match[2]
      elsif match[3]
        html << h(match[3])
        plain << match[3]
      else
        html << h(match[0])
        plain << match[0]
      end
    end
    [html, plain]
  end

  # Returns [html, plain], or nil if the math uses anything unsupported.
  def render_math(src)
    MathParser.new(src).parse
  end

  class MathParser
    def initialize(src)
      @src = src
      @pos = 0
    end

    def parse
      result = parse_until(nil)
      result if result && @pos >= @src.length
    end

    private

    # Parse tokens until `stop` (e.g. "}") or the end of input.
    def parse_until(stop)
      html = +""
      plain = +""
      while @pos < @src.length
        char = @src[@pos]
        if char == stop
          @pos += 1
          return [html, plain]
        end

        token = next_token
        return nil unless token
        html << token[0]
        plain << token[1]
      end
      stop ? nil : [html, plain]
    end

    def next_token
      char = @src[@pos]
      case char
      when "\\"
        command
      when "^", "_"
        @pos += 1
        script(char)
      when "{"
        @pos += 1
        parse_until("}")
      when "}"
        nil
      when /[a-zA-Z]/
        letters = @src[@pos..][/\A[a-zA-Z]+/]
        @pos += letters.length
        ["<i>#{TitleFormatter.h(letters)}</i>", letters]
      when "-"
        @pos += 1
        ["−", "−"]
      else
        @pos += 1
        [TitleFormatter.h(char), char]
      end
    end

    def command
      @pos += 1
      name = @src[@pos..][/\A[a-zA-Z]+/]
      if name.nil?
        # \, \; \! \  spacing, or an escaped character like \{ \$ \%
        char = @src[@pos]
        return nil if char.nil?
        @pos += 1
        return [" ", " "] if [",", ";", ":", " "].include?(char)
        return ["", ""] if char == "!"
        return [TitleFormatter.h(char), char]
      end

      @pos += name.length
      if (symbol = SYMBOLS[name])
        [symbol, symbol]
      elsif name == "mathcal"
        arg = argument
        return nil unless arg && arg.match?(/\A[A-Z]+\z/)
        letters = arg.chars.map { |c| CALLIGRAPHIC[c] }.join
        [letters, letters]
      elsif MATH_FONTS.key?(name)
        arg = argument
        return nil unless arg
        tag = MATH_FONTS[name][0]
        content = TitleFormatter.h(arg)
        [tag ? "<#{tag}>#{content}</#{tag}>" : content, arg]
      end
    end

    # Raw text of a {...} group or a single character
    def argument
      if @src[@pos] == "{"
        close = @src.index("}", @pos)
        return nil unless close
        arg = @src[(@pos + 1)...close]
        @pos = close + 1
        arg.include?("{") ? nil : arg
      elsif @pos < @src.length
        @pos += 1
        @src[@pos - 1]
      end
    end

    # ^x, ^{...}, _x, _{...}
    def script(kind)
      inner = if @src[@pos] == "{"
        @pos += 1
        parse_until("}")
      elsif @src[@pos].to_s.match?(/[a-zA-Z]/)
        # Without braces only one character is raised/lowered: x^ab = x^{a}b
        @pos += 1
        ["<i>#{TitleFormatter.h(@src[@pos - 1])}</i>", @src[@pos - 1]]
      else
        next_token
      end
      return nil unless inner

      tag = kind == "^" ? "sup" : "sub"
      table = kind == "^" ? SUPERSCRIPTS : SUBSCRIPTS
      raw = inner[1].tr("−", "-")
      plain = if raw.chars.all? { |c| table.key?(c) }
        raw.chars.map { |c| table[c] }.join
      else
        "#{kind}#{raw.length > 1 ? "(#{raw})" : raw}"
      end
      ["<#{tag}>#{inner[0]}</#{tag}>", plain]
    end
  end
end
