require "rails_helper"

describe TitleFormatter do
  # Every published title containing LaTeX at the time of writing
  {
    "rr2: An R package to calculate $R^2$s for regression models" =>
      ["rr2: An R package to calculate <i>R</i><sup>2</sup>s for regression models",
       "rr2: An R package to calculate R²s for regression models"],
    "TX$^2$: Transformer eXplainability and eXploration" =>
      ["TX<sup>2</sup>: Transformer eXplainability and eXploration",
       "TX²: Transformer eXplainability and eXploration"],
    "modelling and fitting H$_3^+$ spectra" =>
      ["modelling and fitting H<sub>3</sub><sup>+</sup> spectra",
       "modelling and fitting H₃⁺ spectra"],
    "PyXAB - A Python Library for $\\mathcal{X}$-Armed Bandit" =>
      ["PyXAB - A Python Library for 𝒳-Armed Bandit",
       "PyXAB - A Python Library for 𝒳-Armed Bandit"],
    "$hp\\mathrm{3D}$: A Scalable MPI/OpenMP $hp$-Adaptive Finite Element Software Library" =>
      ["<i>hp</i>3D: A Scalable MPI/OpenMP <i>hp</i>-Adaptive Finite Element Software Library",
       "hp3D: A Scalable MPI/OpenMP hp-Adaptive Finite Element Software Library"],
    "A Python module to combine $p$ values" =>
      ["A Python module to combine <i>p</i> values",
       "A Python module to combine p values"],
    "Swiftest: An \\textit{N}-body Integrator" =>
      ["Swiftest: An <i>N</i>-body Integrator",
       "Swiftest: An N-body Integrator"],
    "An Object-Oriented C\\texttt{++} Library" =>
      ["An Object-Oriented C++ Library",
       "An Object-Oriented C++ Library"]
  }.each do |title, (html, plain)|
    it "renders #{title.inspect}" do
      expect(TitleFormatter.html(title)).to eq(html)
      expect(TitleFormatter.plain(title)).to eq(plain)
    end
  end

  it "leaves titles without LaTeX unchanged" do
    title = "KMC_Lattice v2.0: A Library for Monte Carlo (100% tested)"
    expect(TitleFormatter.html(title)).to eq(title)
    expect(TitleFormatter.plain(title)).to eq(title)
  end

  it "does not treat currency as math" do
    title = "Saving $5 and $10 per run"
    expect(TitleFormatter.html(title)).to eq(title)
    expect(TitleFormatter.plain(title)).to eq(title)
  end

  it "leaves unsupported LaTeX as written" do
    title = "Computing $\\frac{a}{b}$ quickly"
    expect(TitleFormatter.html(title)).to eq(title)
    expect(TitleFormatter.plain(title)).to eq(title)
  end

  it "only raises one character without braces, like LaTeX" do
    expect(TitleFormatter.html("$x^ab$")).to eq("<i>x</i><sup><i>a</i></sup><i>b</i>")
  end

  it "falls back to caret notation when Unicode has no such superscript" do
    expect(TitleFormatter.plain("$k^{max}$")).to eq("k^(max)")
    expect(TitleFormatter.plain("$k_{max}$")).to eq("kₘₐₓ")
  end

  it "decodes stored HTML entities" do
    title = "PointClouds.jl: Fast &amp; flexible processing"
    expect(TitleFormatter.html(title)).to eq("PointClouds.jl: Fast &amp; flexible processing")
    expect(TitleFormatter.plain(title)).to eq("PointClouds.jl: Fast & flexible processing")
  end

  it "escapes HTML in titles" do
    html = TitleFormatter.html("A <b>bold</b> $x^2$ & <script>alert(1)</script>")
    expect(html).to eq("A &lt;b&gt;bold&lt;/b&gt; <i>x</i><sup>2</sup> &amp; &lt;script&gt;alert(1)&lt;/script&gt;")
    expect(html).to be_html_safe
  end

  it "handles blank titles" do
    expect(TitleFormatter.html(nil)).to eq("")
    expect(TitleFormatter.plain(nil)).to eq("")
  end
end
