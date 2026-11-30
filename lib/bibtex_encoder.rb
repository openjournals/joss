# Helpers for producing BibTeX that compiles with classic (8-bit) BibTeX and
# pdfLaTeX, not just biber/LuaLaTeX.
#
# Classic BibTeX works on bytes, so raw UTF-8 in author names gets corrupted
# when a style abbreviates given names (e.g. "Štefan" -> "Å."). Encoding
# accented letters as braced LaTeX commands ({\v{S}}tefan) avoids this, and
# BibTeX treats the braced group as a single "special character" when sorting
# and abbreviating.
module BibtexEncoder
  # Unicode combining marks -> LaTeX accent commands
  ACCENTS = {
    "̀" => "`",  # grave
    "́" => "'",  # acute
    "̂" => "^",  # circumflex
    "̃" => "~",  # tilde
    "̄" => "=",  # macron
    "̆" => "u",  # breve
    "̇" => ".",  # dot above
    "̈" => "\"", # diaeresis
    "̊" => "r",  # ring above
    "̋" => "H",  # double acute
    "̌" => "v",  # caron
    "̣" => "d",  # dot below
    "̧" => "c",  # cedilla
    "̨" => "k",  # ogonek
    "̱" => "b"   # macron below
  }.freeze

  # Accents placed above the letter; i and j lose their dot under these.
  ACCENTS_ABOVE = %w[` ' ^ ~ = u . " r H v].freeze

  # Letters that don't decompose into base + combining mark
  SPECIAL_LETTERS = {
    "ß" => "{\\ss}",
    "æ" => "{\\ae}", "Æ" => "{\\AE}",
    "œ" => "{\\oe}", "Œ" => "{\\OE}",
    "ø" => "{\\o}",  "Ø" => "{\\O}",
    "ł" => "{\\l}",  "Ł" => "{\\L}",
    "ı" => "{\\i}",  "ȷ" => "{\\j}"
  }.freeze

  # Characters that are special to LaTeX and appear in plain-text metadata
  LATEX_SPECIALS = {
    "&" => "\\&",
    "%" => "\\%",
    "#" => "\\#",
    "_" => "\\_"
  }.freeze

  module_function

  # Encode a person's name: escape LaTeX specials and convert accented
  # letters to LaTeX commands. Characters with no LaTeX equivalent here
  # (e.g. CJK) are left as UTF-8.
  def encode_name(text)
    return text if text.blank?
    text.to_s.unicode_normalize(:nfc).each_grapheme_cluster.map { |char| encode_char(char) }.join
  end

  # Escape LaTeX specials in a title, leaving any $...$ math untouched so
  # titles that deliberately use inline math keep working.
  def encode_title(text)
    return text if text.blank?
    text.to_s.split(/(\$[^$]*\$)/).map do |segment|
      segment.start_with?("$") && segment.end_with?("$") && segment.length > 1 ? segment : escape_specials(segment)
    end.join
  end

  # A citation key made only of ASCII letters and digits, e.g.
  # "Ospina De Los Ríos" -> "OspinaDeLosRios".
  def key_fragment(text)
    # Strip combining marks first: I18n's table misses letters with stacked
    # accents (e.g. "ễ"), which it would otherwise drop entirely.
    unaccented = text.to_s.unicode_normalize(:nfd).gsub(/\p{Mn}/, "")
    I18n.transliterate(unaccented, replacement: "").gsub(/[^A-Za-z0-9]/, "")
  end

  def escape_specials(text)
    text.gsub(/[&%#_]/, LATEX_SPECIALS)
  end

  def encode_char(char)
    return escape_specials(char) if char.ascii_only?
    return SPECIAL_LETTERS[char] if SPECIAL_LETTERS.key?(char)

    base, *marks = char.unicode_normalize(:nfd).chars
    commands = marks.map { |mark| ACCENTS[mark] }
    return char if base.nil? || !base.ascii_only? || marks.empty? || commands.any?(&:nil?)

    # Nest accents innermost-first, e.g. ế -> {\'{\^{e}}}
    inner = base
    if %w[i j].include?(base) && ACCENTS_ABOVE.include?(commands.first)
      inner = "\\#{base}"
    end
    commands.each { |command| inner = "\\#{command}{#{inner}}" }
    "{#{inner}}"
  end
end
