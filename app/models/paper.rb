require 'open3'

class Paper < ApplicationRecord
  searchkick index_name: "joss-production"

  include SettingsHelper
  serialize :activities, type: Hash, coder: YAML
  serialize :metadata, type: Hash, coder: YAML

  belongs_to :submitting_author,
             class_name: 'User',
             validate: true,
             foreign_key: "user_id"

  belongs_to :track, optional: true
  belongs_to :editor, optional: true
  belongs_to :eic,
             class_name: 'Editor',
             optional: true,
             foreign_key: "eic_id"

  belongs_to :retracted_paper,
             class_name: 'Paper',
             optional: true,
             foreign_key: "retraction_for_id"

  has_one :retraction_paper,
          class_name: 'Paper',
          foreign_key: "retraction_for_id",
          inverse_of: :retracted_paper

  has_many :invitations
  has_many :issue_comments, dependent: :delete_all
  has_many :notes
  has_many :votes
  has_many :in_scope_votes,
           -> { in_scope },
           class_name: 'Vote'

  has_many :out_of_scope_votes,
           -> { out_of_scope },
           class_name: 'Vote'

  include AASM

  aasm column: :state do
    state :submitted, initial: true
    state :review_pending
    state :under_review
    state :review_completed
    state :superceded
    state :accepted
    state :rejected
    state :retracted
    state :withdrawn

    event :reject do
      transitions to: :rejected, after: :expire_invitations
    end

    event :start_meta_review do
      transitions from: :submitted, to: :review_pending, if: :create_meta_review_issue
    end

    event :start_review do
      transitions from: :review_pending, to: :under_review, if: :create_review_issue
    end

    event :accept do
      transitions to: :accepted
    end

    event :withdraw do
      transitions to: :withdrawn, after: :expire_invitations
    end

    event :retract do
      transitions to: :retracted
    end
  end

  # States an AEiC may set directly from the web UI to bring a paper back in
  # sync with what happened on GitHub (e.g. a rejection that was reversed).
  # Publication states (accepted, retracted, superceded) are excluded as they
  # have side effects well beyond the state column.
  MANUALLY_ASSIGNABLE_STATES = [
    "submitted",
    "review_pending",
    "under_review",
    "rejected",
    "withdrawn"
  ].freeze

  VISIBLE_STATES = [
    "accepted",
    "superceded",
    "retracted"
  ].freeze

  PUBLIC_IN_PROGRESS_STATES = [
    "under_review",
    "review_pending"
  ].freeze

  IN_PROGRESS_STATES = [
    "submitted",
    "under_review",
    "review_pending"
  ].freeze

  INVISIBLE_STATES = [
    "submitted",
    "rejected",
    "withdrawn"
  ].freeze

  SUBMISSION_KINDS = [
    "new",
    "resubmission",
    "new version"
  ]

  # Languages we don't show in the UI
  IGNORED_LANGUAGES = [
    'Shell',
    'TeX',
    'Makefile',
    'HTML',
    'CSS',
    'CMake',
    'Dockerfile',
    'Batchfile'
  ].freeze

  default_scope  { order(created_at: :desc) }
  scope :recent, lambda { where('created_at > ?', 1.week.ago) }
  scope :submitted, lambda { where('state = ?', 'submitted') }

  scope :since, -> (date) { where('accepted_at >= ?', date) }
  scope :in_progress, -> { where(state: IN_PROGRESS_STATES) }
  scope :public_in_progress, -> { where(state: PUBLIC_IN_PROGRESS_STATES) }
  scope :visible, -> { where(state: VISIBLE_STATES) }
  scope :invisible, -> { where(state: INVISIBLE_STATES) }
  scope :public_everything, lambda { where('state NOT IN (?)', ['submitted', 'rejected', 'withdrawn']) }
  scope :everything, lambda { where('state NOT IN (?)', ['rejected', 'withdrawn']) }
  scope :search_import, -> { where(state: VISIBLE_STATES) }
  scope :not_archived, -> { where('archived = ?', false) }
  scope :by_track, -> (track_id) { where('track_id = ?', track_id) }
  scope :query_scoped, -> { where("labels->>'query-scope' IS NOT NULL") }

  before_create :set_sha, :set_last_activity
  after_create :notify_editors, :notify_author

  validates_presence_of :title, message: "The paper must have a title"
  validates_presence_of :repository_url, message: "Repository address can't be blank"
  validates_presence_of :software_version, message: "Version can't be blank"
  validates_presence_of :body, message: "Description can't be blank"
  validates_presence_of :track_id, on: :create, message: "You must select a valid subject for the paper", if: Proc.new { JournalFeatures.tracks? }
  validates :kind, inclusion: { in: Rails.application.settings["paper_types"] }, allow_nil: true
  validates :submission_kind, inclusion: { in: SUBMISSION_KINDS, message: "You must select a submission type" }, allow_nil: false
  validates_format_of :repository_url, with: /\Ahttps?:\/\/\S+\z/i, on: :create, message: "Repository URL must be a single http(s) URL with no whitespace"
  validate :check_blocklist, on: :create, unless: :is_a_retraction_notice?
  validate :check_repository_address, on: :create, unless: Proc.new {|paper| Rails.env.development? || paper.is_a_retraction_notice?}

  # Deliberately vague: we don't want to tell a spammer which of their details
  # tripped the block.
  BLOCKED_SUBMISSION_MESSAGE = "We're unable to accept this submission. If you believe this is an error, please contact the editorial team."

  def notify_editors
    Notifications.submission_email(self).deliver_now unless self.is_a_retraction_notice?
  end

  def notify_author
    Notifications.author_submission_email(self).deliver_now unless self.is_a_retraction_notice?
  end

  # Only index papers that are visible
  def should_index?
    !invisible?
  end

  def search_data
    {
      accepted_at: accepted_at,
      authors: scholar_authors,
      reviewers: metadata_reviewers,
      editor: metadata_editor,
      issue: issue,
      languages: language_tags,
      page: page,
      tags: author_tags,
      title: scholar_title,
      volume: volume,
      year: year
    }
  end

  def self.featured
    # TODO: Make this a thing
    Paper.first
  end

  def self.popular
    recent
  end

  def self.prior_submissions_for(repository_url, excluding_id: nil)
    return none if repository_url.blank?

    scope = where("lower(repository_url) IN (?)", repository_url_variants(repository_url))
    scope = scope.where.not(id: excluding_id) if excluding_id
    scope
  end

  def self.repository_url_variants(repository_url)
    base = repository_url.to_s.downcase.strip.sub(/\/?(\.git\/?)?\z/, '')
    [base, "#{base}/", "#{base}.git", "#{base}.git/"].uniq
  end

  def prior_submissions
    self.class.prior_submissions_for(repository_url, excluding_id: id)
  end

  def published?
    accepted? || retracted?
  end

  def is_a_retraction_notice?
    retraction_for_id.present?
  end

  def submitted_by?(user)
    user.present? && user_id == user.id
  end

  def invite_editor(editor_handle)
    return false unless editor = Editor.find_by_login(editor_handle)
    Notifications.editor_invite_email(self, editor).deliver_now
    invitations.create(editor: editor)
  end

  def expire_invitations
    Invitation.expire_all_for_paper(self)
  end

  # Directly set the paper's state, bypassing the AASM events. This is a repair
  # tool for AEiCs when the JOSS record has drifted from GitHub (the normal
  # reject/withdraw path is editorialbot). Returns false with an error on the
  # record if the target state isn't allowed or doesn't make sense for this
  # paper.
  def change_state_to(new_state)
    new_state = new_state.to_s

    unless MANUALLY_ASSIGNABLE_STATES.include?(new_state)
      errors.add(:state, "cannot be manually set to '#{new_state}'")
      return false
    end

    if new_state == state
      errors.add(:state, "is already '#{new_state}'")
      return false
    end

    if new_state == "review_pending" && meta_review_issue_id.blank?
      errors.add(:state, "cannot be set to 'review_pending' without a pre-review issue. Use 'Start pre review' instead.")
      return false
    end

    if new_state == "under_review" && review_issue_id.blank?
      errors.add(:state, "cannot be set to 'under_review' without a review issue.")
      return false
    end

    update(state: new_state)
  end

  def scholar_title
    return nil unless published?
    metadata['paper']['title']
  end

  def scholar_authors
    return nil unless published?
    metadata['paper']['authors'].collect {|a| "#{a['given_name']} #{a['middle_name']} #{a['last_name']}".squish}.join(', ')
  end

  def bibtex_authors
    return nil unless published?
    metadata['paper']['authors'].collect do |a|
      given_parts = [a['given_name'], a['middle_name']].compact.join(' ')
      name = given_parts.present? ? "#{a['last_name']}, #{given_parts}" : a['last_name']
      BibtexEncoder.encode_name(name)
    end.join(' and ')
  end

  def bibtex_title
    return nil unless published?
    # Some stored titles contain HTML entities (e.g. "Fast &amp; flexible"), so
    # decode them first or they'd come out as "\&amp;".
    BibtexEncoder.encode_title(CGI.unescapeHTML(scholar_title.to_s))
  end

  # Citation keys must be plain ASCII with no spaces, so transliterate the
  # first author's last name (falling back to the DOI suffix if nothing is left).
  def bibtex_key
    return nil unless published?
    base = BibtexEncoder.key_fragment(metadata['paper']['authors'].first['last_name'])
    base = BibtexEncoder.key_fragment(doi.to_s.split('/').last) if base.blank?
    "#{base}#{year}"
  end

  def language_tags
    return [] unless published?
    metadata['paper']['languages'] - IGNORED_LANGUAGES
  end

  def author_tags
    return [] unless published?
    if metadata['paper']['tags']
      return metadata['paper']['tags'] - language_tags
    else
      return []
    end
  end

  def metadata_reviewers
    return [] unless published?
    metadata['paper']['reviewers']
  end

  def metadata_editor
    return nil unless published?
    metadata['paper']['editor']
  end

  def metadata_authors
    return nil unless published?
    metadata['paper']['authors']
  end

  def issue
    return nil unless published?
    metadata['paper']['issue']
  end

  def volume
    return nil unless published?
    metadata['paper']['volume']
  end

  def year
    return nil unless published?
    metadata['paper']['year']
  end

  def page
    return nil unless published?
    metadata['paper']['page']
  end

  def to_param
    sha
  end

  def invisible?
    INVISIBLE_STATES.include?(state)
  end

  def pretty_repository_name
    if repository_url.include?('github.com')
      name, owner = repository_url.scan(/(?<=github.com\/).*/i).first.split('/')
      return "#{name} / #{owner}"
    else
      return repository_url
    end
  end

  # Make sure that DOIs have a full http URL
  # e.g. turn 10.6084/m9.figshare.828487 into https://doi.org/10.6084/m9.figshare.828487
  def archive_doi_url
    return "DOI pending" unless archive_doi

    bare_doi = archive_doi[/\b(10[.][0-9]{4,}(?:[.][0-9]+)*\/(?:(?!["&\'<>])\S)+)\b/]

    if archive_doi.include?("https://doi.org/")
      return archive_doi.gsub(/\"/, "")
    elsif bare_doi
      return "https://doi.org/#{bare_doi}".gsub(/\"/, "")
    else
      return archive_doi.gsub(/\"/, "")
    end
  end

  # A 5-figure integer used to produce the Journal DOI
  def journal_id
    if self.is_a_retraction_notice?
      return retracted_paper.journal_id + "R"
    else
      id = "%05d" % review_issue_id
      return "#{setting(:abbreviation).downcase}.#{id}"
    end
  end

  # This URL returns the 'DOI optimized' representation of a URL for a paper
  # e.g. https://joss.theoj.org/papers/10.21105/joss.01632 rather than something
  # with the SHA e.g. https://joss.theoj.org/papers/5e290cb57b61f83de4460fd0eca22726
  # This URL format only works for accepted papers so falls back to the SHA
  # version if no DOI is set.
  def seo_url
    if accepted?
      "#{Rails.application.settings["url"]}/papers/10.21105/#{journal_id}"
    else
      "#{Rails.application.settings["url"]}/papers/#{to_param}"
    end
  end

  # Return the seo_url plus '.pdf'. This is for Google Scholar so that we can
  # point to PDFs on the same domain as the paper landing page (the PDF bytes
  # are proxied from pdf_url by PapersController#show, not redirected).
  def seo_pdf_url
    "#{seo_url}.pdf"
  end

  # Where to find the PDF for this paper
  def pdf_url
    doi_to_file = doi.gsub('/', '.')

    "#{Rails.application.settings["papers_html_url"]}/#{journal_id}/#{doi_to_file}.pdf"
  end

  # 'reviewers' should be a string (and may be comma-separated)
  def review_body(editor, reviewers, branch=nil)
    reviewers = reviewers.split(',').each {|r| r.prepend('@')}
    ApplicationController.render(
      template: 'shared/review_body',
      formats: :text,
      locals: { paper: self, editor: "@#{editor}", reviewers: reviewers, branch: branch }
    )
  end

  # Create a review issue (we know the reviewer and editor at this point)
  # Return false if the review_issue_id is already set
  # Return false if the editor login doesn't match one of the known editors
  def create_review_issue(editor_handle, reviewers, branch=nil)
    return false if review_issue_id
    return false unless editor = Editor.where("lower(login) = ?", editor_handle.downcase).first

    if labels.any?
      new_labels = labels.keys + ["review"] - ["pre-review", "waitlisted"]
    else
      new_labels = ["review"]
    end


    issue = GITHUB.create_issue(Rails.application.settings["reviews"],
                                "[REVIEW]: #{self.title}",
                                review_body(editor_handle, reviewers, branch),
                                { assignees: [editor_handle],
                                  labels: new_labels.join(",") })

    set_review_issue(issue.number)
    set_editor(editor)
    set_reviewers(reviewers)
  end

  # Update the paper with the reviewer GitHub handles
  def set_reviewers(reviewers)
    reviewers = reviewers.split(',').each(&:strip!).each {|r| r.prepend('@') unless r.start_with?('@') }
    self.update_attribute(:reviewers, reviewers)
  end

  # The GitHub issue whose header is the source of truth for reviewers: the
  # review issue once it exists, otherwise the pre-review issue.
  def reviewers_source_issue_id
    review_issue_id.presence || meta_review_issue_id
  end

  # Bring the reviewers column in line with the reviewers-list header of the
  # given issue body. editorialbot edits the issue body whenever a reviewer is
  # added or removed but does not notify JOSS, so we read it back from the
  # issue instead. Returns true if the column changed.
  def sync_reviewers_from_issue_body(body)
    parsed = IssueHeader.reviewers(body)
    return false if parsed.nil?

    current = reviewers.to_a.map(&:downcase).sort
    return false if current == parsed.map(&:downcase).sort

    update_column(:reviewers, parsed)
    true
  end

  # Updated the paper with the editor_id
  def set_editor(editor)
    self.update_attribute(:editor_id, editor.id)
    Invitation.resolve_pending(self, editor)
  end

  # Update the Paper review_issue_id field
  def set_review_issue(issue_number)
    self.update_attribute(:review_issue_id, issue_number)
  end

  def meta_review_body(editor, eic_name)
    if editor.strip.empty?
      locals = { paper: self, suggested_editor: "Pending", eic_name: eic_name }
    else
      locals = { paper: self, suggested_editor: "#{editor}", eic_name: eic_name }
    end
    ApplicationController.render(
      template: 'shared/meta_view_body',
      formats: :text,
      locals: locals
    )
  end

  # Create a review meta-issue for assigning reviewers
  def create_meta_review_issue(editor_handle, eic, new_track_id=nil)
    return false if meta_review_issue_id

    set_track_id(new_track_id) if new_track_id.present?
    new_labels = ["pre-review"]
    new_labels << self.track.label if self.track && JournalFeatures.tracks?

    issue = GITHUB.create_issue(Rails.application.settings["reviews"],
                                "[PRE REVIEW]: #{self.title}",
                                meta_review_body(editor_handle, eic.full_name),
                                { labels: new_labels.join(",") })

    set_meta_review_issue(issue.number)
    set_meta_eic(eic)
  end

  # Update the Paper meta_review_issue_id field
  def set_meta_review_issue(issue_number)
    self.update_attribute(:meta_review_issue_id, issue_number)
  end

  def set_meta_eic(eic)
    self.update_attribute(:eic_id, eic.id)
  end

  def set_track_id(new_track_id)
    self.update_attribute(:track_id, new_track_id) if new_track_id != self.track_id
  end

  def move_to_track(new_track)
    return if new_track.nil?
    old_track = self.track
    current_label = self.track.present? ? self.track.label : ""
    if current_label != new_track.label
      set_track_id(new_track.id)

      Notifications.notify_new_aeic(self, old_track, new_track).deliver_now

      if self.meta_review_issue_id
        GITHUB.remove_label(Rails.application.settings["reviews"], self.meta_review_issue_id, current_label) if current_label.present?
        GITHUB.add_labels_to_an_issue(Rails.application.settings["reviews"], self.meta_review_issue_id, [new_track.label])
      end

      if self.review_issue_id
        GITHUB.remove_label(Rails.application.settings["reviews"], self.review_issue_id, current_label) if current_label.present?
        GITHUB.add_labels_to_an_issue(Rails.application.settings["reviews"], self.review_issue_id, [new_track.label])
      end
    end
  end

  def meta_review_url
    "https://github.com/#{Rails.application.settings["reviews"]}/issues/#{self.meta_review_issue_id}"
  end

  def review_url
    "https://github.com/#{Rails.application.settings["reviews"]}/issues/#{self.review_issue_id}"
  end

  def update_review_issue(comment)
    GITHUB.add_comment(Rails.application.settings["reviews"], self.review_issue_id, comment)
  end

  def pretty_state
    state.humanize.downcase
  end

  # Returns DOI with URL e.g. "https://doi.org/10.21105/joss.00001"
  def cross_ref_doi_url
    "https://doi.org/#{doi}"
  end

  def status_badge
    prefix = setting(:abbreviation)

    case self.state.to_s
    when "submitted"
      "<svg xmlns='http://www.w3.org/2000/svg' width='108' height='20'><linearGradient id='b' x2='0' y2='100%'><stop offset='0' stop-color='#bbb' stop-opacity='.1'/><stop offset='1' stop-opacity='.1'/></linearGradient><mask id='a'><rect width='108' height='20' rx='3' fill='#fff'/></mask><g mask='url(#a)'><path fill='#555' d='M0 0h40v20H0z'/><path fill='#007ec6' d='M40 0h68v20H40z'/><path fill='url(#b)' d='M0 0h108v20H0z'/></g><g fill='#fff' text-anchor='middle' font-family='DejaVu Sans,Verdana,Geneva,sans-serif' font-size='11'><text x='20' y='15' fill='#010101' fill-opacity='.3'>#{prefix}</text><text x='20' y='14'>#{prefix}</text><text x='73' y='15' fill='#010101' fill-opacity='.3'>Submitted</text><text x='73' y='14'>Submitted</text></g></svg>"
    when "review_pending"
      "<svg xmlns='http://www.w3.org/2000/svg' width='108' height='20'><linearGradient id='b' x2='0' y2='100%'><stop offset='0' stop-color='#bbb' stop-opacity='.1'/><stop offset='1' stop-opacity='.1'/></linearGradient><mask id='a'><rect width='108' height='20' rx='3' fill='#fff'/></mask><g mask='url(#a)'><path fill='#555' d='M0 0h40v20H0z'/><path fill='#007ec6' d='M40 0h68v20H40z'/><path fill='url(#b)' d='M0 0h108v20H0z'/></g><g fill='#fff' text-anchor='middle' font-family='DejaVu Sans,Verdana,Geneva,sans-serif' font-size='11'><text x='20' y='15' fill='#010101' fill-opacity='.3'>#{prefix}</text><text x='20' y='14'>#{prefix}</text><text x='73' y='15' fill='#010101' fill-opacity='.3'>Submitted</text><text x='73' y='14'>Submitted</text></g></svg>"
    when "under_review"
      "<svg xmlns='http://www.w3.org/2000/svg' width='129' height='20'><linearGradient id='b' x2='0' y2='100%'><stop offset='0' stop-color='#bbb' stop-opacity='.1'/><stop offset='1' stop-opacity='.1'/></linearGradient><mask id='a'><rect width='129' height='20' rx='3' fill='#fff'/></mask><g mask='url(#a)'><path fill='#555' d='M0 0h40v20H0z'/><path fill='#dfb317' d='M40 0h89v20H40z'/><path fill='url(#b)' d='M0 0h129v20H0z'/></g><g fill='#fff' text-anchor='middle' font-family='DejaVu Sans,Verdana,Geneva,sans-serif' font-size='11'><text x='20' y='15' fill='#010101' fill-opacity='.3'>#{prefix}</text><text x='20' y='14'>#{prefix}</text><text x='83.5' y='15' fill='#010101' fill-opacity='.3'>Under Review</text><text x='83.5' y='14'>Under Review</text></g></svg>"
    when "review_completed"
      "<svg xmlns='http://www.w3.org/2000/svg' width='150' height='20'><linearGradient id='b' x2='0' y2='100%'><stop offset='0' stop-color='#bbb' stop-opacity='.1'/><stop offset='1' stop-opacity='.1'/></linearGradient><mask id='a'><rect width='150' height='20' rx='3' fill='#fff'/></mask><g mask='url(#a)'><path fill='#555' d='M0 0h40v20H0z'/><path fill='#dfb317' d='M40 0h110v20H40z'/><path fill='url(#b)' d='M0 0h150v20H0z'/></g><g fill='#fff' text-anchor='middle' font-family='DejaVu Sans,Verdana,Geneva,sans-serif' font-size='11'><text x='20' y='15' fill='#010101' fill-opacity='.3'>#{prefix}</text><text x='20' y='14'>#{prefix}</text><text x='94' y='15' fill='#010101' fill-opacity='.3'>Review Complete</text><text x='94' y='14'>Review Complete</text></g></svg>"
    when "accepted"
      "<svg xmlns='http://www.w3.org/2000/svg' width='168' height='20'><linearGradient id='b' x2='0' y2='100%'><stop offset='0' stop-color='#bbb' stop-opacity='.1'/><stop offset='1' stop-opacity='.1'/></linearGradient><mask id='a'><rect width='168' height='20' rx='3' fill='#fff'/></mask><g mask='url(#a)'><path fill='#555' d='M0 0h39v20H0z'/><path fill='#4c1' d='M39 0h129v20H39z'/><path fill='url(#b)' d='M0 0h168v20H0z'/></g><g fill='#fff' text-anchor='middle' font-family='DejaVu Sans,Verdana,Geneva,sans-serif' font-size='11'><text x='19.5' y='15' fill='#010101' fill-opacity='.3'>#{prefix}</text><text x='19.5' y='14'>#{prefix}</text><text x='102.5' y='15' fill='#010101' fill-opacity='.3'>#{self.doi}</text><text x='102.5' y='14'>#{self.doi}</text></g></svg>"
    when "rejected"
      "<svg xmlns='http://www.w3.org/2000/svg' width='100' height='20'><linearGradient id='b' x2='0' y2='100%'><stop offset='0' stop-color='#bbb' stop-opacity='.1'/><stop offset='1' stop-opacity='.1'/></linearGradient><mask id='a'><rect width='100' height='20' rx='3' fill='#fff'/></mask><g mask='url(#a)'><path fill='#555' d='M0 0h40v20H0z'/><path fill='#e05d44' d='M40 0h60v20H40z'/><path fill='url(#b)' d='M0 0h100v20H0z'/></g><g fill='#fff' text-anchor='middle' font-family='DejaVu Sans,Verdana,Geneva,sans-serif' font-size='11'><text x='20' y='15' fill='#010101' fill-opacity='.3'>#{prefix}</text><text x='20' y='14'>#{prefix}</text><text x='69' y='15' fill='#010101' fill-opacity='.3'>Rejected</text><text x='69' y='14'>Rejected</text></g></svg>"
    when "retracted"
      "<svg xmlns='http://www.w3.org/2000/svg' width='100' height='20'><linearGradient id='b' x2='0' y2='100%'><stop offset='0' stop-color='#bbb' stop-opacity='.1'/><stop offset='1' stop-opacity='.1'/></linearGradient><mask id='a'><rect width='100' height='20' rx='3' fill='#fff'/></mask><g mask='url(#a)'><path fill='#555' d='M0 0h40v20H0z'/><path fill='#e05d44' d='M40 0h60v20H40z'/><path fill='url(#b)' d='M0 0h100v20H0z'/></g><g fill='#fff' text-anchor='middle' font-family='DejaVu Sans,Verdana,Geneva,sans-serif' font-size='11'><text x='20' y='15' fill='#010101' fill-opacity='.3'>#{prefix}</text><text x='20' y='14'>#{prefix}</text><text x='69' y='15' fill='#010101' fill-opacity='.3'>Rejected</text><text x='69' y='14'>Retracted</text></g></svg>"
    else
      "<svg xmlns='http://www.w3.org/2000/svg' width='102' height='20'><linearGradient id='b' x2='0' y2='100%'><stop offset='0' stop-color='#bbb' stop-opacity='.1'/><stop offset='1' stop-opacity='.1'/></linearGradient><mask id='a'><rect width='102' height='20' rx='3' fill='#fff'/></mask><g mask='url(#a)'><path fill='#555' d='M0 0h40v20H0z'/><path fill='#9f9f9f' d='M40 0h62v20H40z'/><path fill='url(#b)' d='M0 0h102v20H0z'/></g><g fill='#fff' text-anchor='middle' font-family='DejaVu Sans,Verdana,Geneva,sans-serif' font-size='11'><text x='20' y='15' fill='#010101' fill-opacity='.3'>#{prefix}</text><text x='20' y='14'>#{prefix}</text><text x='70' y='15' fill='#010101' fill-opacity='.3'>Unknown</text><text x='70' y='14'>Unknown</text></g></svg>"
    end
  end

  def status_badge_url
    "#{Rails.application.settings["url"]}/papers/10.21105/#{journal_id}/status.svg"
  end

  def markdown_code
    "[![DOI](#{status_badge_url})](https://doi.org/#{doi})"
  end

private

  def check_blocklist
    if BlocklistEntry.blocks_submission?(user: submitting_author, repository_url: repository_url)
      @blocked_submission = true
      errors.add(:base, BLOCKED_SUBMISSION_MESSAGE)
    end
  end

  def check_repository_address
    return false if errors[:repository_url].any? || @blocked_submission
    stdout_str, stderr_str, status = Open3.capture3("git", "ls-remote", "--", repository_url)

    if !status.success?
      errors.add(:base, :invalid, message: "Invalid Git repository address. Check that the repository can be cloned using the value entered in the form, and that access doesn't require authentication.")
      return false
    end
  end

  def set_sha
    self.sha ||= SecureRandom.hex
  end

  def set_last_activity
    self.last_activity = Time.now
  end
end
