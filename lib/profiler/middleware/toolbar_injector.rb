# frozen_string_literal: true

require "json"
require "strscan"
require "active_support/core_ext/string/output_safety"

module Profiler
  module Middleware
    class ToolbarInjector
      # The only characters HTML counts as white space between attributes (\s also takes \v).
      WS = "[\\t\\n\\f\\r ]"
      # Elements whose content the browser does not parse as markup: a </body> inside one of
      # them is text, not the end of the page. Each maps to the end tag that closes it.
      RAW_TEXT_ELEMENTS = %w[script style textarea title xmp iframe noembed noframes noscript]
                          .to_h { |name| [name, %r{</#{name}(?=#{WS}|[/>])}i] }.freeze
      # Never closed: whatever follows it is text.
      PLAINTEXT = "plaintext"
      # An attribute as the HTML tokenizer reads it: the name may start with = (or a quote),
      # and a value only follows a name, after =. A quoted value may hold a > or a </body>.
      ATTRIBUTE = %r{
        [^\t\n\f\r\ />][^\t\n\f\r\ />=]*+
        (?:#{WS}*+(?:=#{WS}*+(?:"[^"]*+"|'[^']*+'|[^\t\n\f\r\ >"'][^\t\n\f\r\ >]*+|(?=>))|(?!=)))
      }x
      # The rest of a tag, up to its >. A quoted value that is never closed fails the match,
      # as does a tag without its >. Possessive, so that a failure costs no backtracking.
      TAG_REST = %r{(?:#{WS}++|/|#{ATTRIBUTE})*+>}
      # A whole start or end tag, read after its <: the slash and the name are captured.
      TAG = %r{(/)?([a-z][^\t\n\f\r\ />]*+)#{TAG_REST}}i
      # Text and complete tags that cannot hold the page's end, skipped in one match: every tag
      # but </body>, a raw-text element, <plaintext>, a comment, a declaration or a tag left
      # open, which the scan below reads one by one. A tag here is read with TAG_REST, as there.
      NAME_END = "(?=[\\t\\n\\f\\r\\ />])"
      PLAIN_MARKUP = %r{
        (?:
          [^<]++
          | <(?:/(?!body#{NAME_END})|(?!(?:#{(RAW_TEXT_ELEMENTS.keys + [PLAINTEXT]).join("|")})#{NAME_END}))
            [a-z][^\t\n\f\r\ />]*+#{TAG_REST}
        )*+
      }xi

      INTERCEPTOR_PATH = File.expand_path("../../../app/assets/javascript/profiler-ajax-interceptor.js", __dir__)

      class << self
        # The script is the same for every request of a version of the gem: read once. A failed
        # read is not kept, so that the next request tries again.
        def ajax_interceptor_code
          @ajax_interceptor_code ||= File.read(INTERCEPTOR_PATH).freeze
        rescue => e
          Profiler.log_error("ToolbarInjector: could not load the AJAX interceptor script", e)
          ""
        end

        # The toolbar CSS is a constant of the class too, built once.
        def toolbar_styles
          @toolbar_styles ||= build_toolbar_styles
        end
      end

      def initialize(body, token, nonce = nil)
        @body = body
        @token = token
        @nonce = nonce
      end

      def inject
        content = extract_content(@body)
        # Bytes, so that a page that is not valid UTF-8 can still be scanned.
        bytes = content.b
        position = closing_body_position(bytes)
        return @body unless position

        injected_content = bytes.insert(position, toolbar_html.b).force_encoding(content.encoding)

        # Return as array for Rack compatibility
        [injected_content]
      end

      private

      # Byte offset of the </body> that closes the page: the last one outside comments, tags
      # (an attribute value) and raw-text elements, where a page can carry the string
      # "</body>" (a script building markup, a cached fragment in a final comment). nil when
      # there is none, or when the page leaves a comment, a tag, a quoted value or a raw-text
      # element open, or holds a <plaintext> or a double-escaped script: no toolbar rather than
      # a toolbar in the wrong place.
      def closing_body_position(bytes)
        scanner = StringScanner.new(bytes)
        position = nil

        loop do
          skip_plain_markup(scanner)
          break unless scanner.skip_until(/</)

          start = scanner.pos - 1

          if scanner.skip(TAG)
            name = scanner[2]
            name = name.downcase if name.match?(/[A-Z]/)

            if scanner[1]
              position = start if name == "body"
              next
            end
            return nil if name == PLAINTEXT
            next unless (end_tag = RAW_TEXT_ELEMENTS[name])

            text_start = scanner.pos
            return nil unless scanner.skip_until(end_tag)
            return nil if name == "script" && double_escaped?(bytes, text_start, scanner.pos - scanner.matched_size)
            return nil unless scanner.skip(TAG_REST)
          elsif scanner.match?(%r{/?[a-z]}i)
            # A tag, or a quoted value in it, that is never closed.
            return nil
          elsif scanner.skip(/!--/)
            # <!--> and <!---> are complete comments.
            next if scanner.skip(/-?>/) || scanner.skip_until(/-->/)

            return nil
          elsif scanner.skip(/!\[CDATA\[/)
            # A bogus comment up to the first > in HTML, a CDATA section up to ]]> in <svg> or
            # <math>: go on only when both end at the same place.
            return nil unless scanner.skip_until(/>/) && bytes.byteslice(scanner.pos - 3, 3) == "]]>"
          elsif scanner.skip(%r{[!?/]})
            # <!DOCTYPE>, <?xml ?>, </ not followed by a letter: a bogus comment, up to its >.
            return nil unless scanner.skip_until(/>/)
          end
        end

        position
      end

      # A page is mostly ordinary text and tags: one match instead of one scan step per tag.
      def skip_plain_markup(scanner)
        scanner.skip(PLAIN_MARKUP)
      end

      # In a script, <!-- followed by <script enters a state where </script> does not close it.
      # Only the script itself is searched, so that a page of many scripts is read in linear
      # time.
      def double_escaped?(bytes, from, to)
        text = bytes.byteslice(from, to - from)
        comment = text.index("<!--")
        comment ? text.match?(%r{<script(?:#{WS}|[/>])}i, comment) : false
      end

      def ajax_interceptor_script
        return "" unless Profiler.configuration.track_ajax

        <<~HTML
          <script#{nonce_attr}>
            window.__PROFILER_PARENT_TOKEN__ = #{js_token};
          </script>
          <script#{nonce_attr}>
            #{ajax_interceptor_code}
          </script>
        HTML
      end

      def ajax_interceptor_code
        self.class.ajax_interceptor_code
      end

      # The middleware hands over the page it has already read: an Array of parts, or a String.
      # Never a body to iterate, which would drain a stream and close it.
      def extract_content(body)
        body.is_a?(String) ? body : Array(body).join
      end

      def toolbar_html
        <<~HTML
          #{ajax_interceptor_script}
          <style#{nonce_attr}>#{self.class.toolbar_styles}</style>
          <div id="profiler-toolbar" class="profiler-root" data-token="#{ERB::Util.html_escape(@token)}"></div>
          <button id="profiler-toolbar-toggle" class="profiler-root" title="Toggle profiler (Alt+P)"><span class="profiler-toggle-icon">&#9654;</span></button>
          <script#{nonce_attr}>(function(){function g(k){try{return localStorage.getItem(k)}catch(e){return null}}var c=g('profiler-toolbar-collapsed')==='true',t=g('profiler-theme'),theme=t==='light'?'light':t==='dark'?'dark':(window.matchMedia('(prefers-color-scheme:light)').matches?'light':'dark'),el=document.getElementById('profiler-toolbar'),tog=document.getElementById('profiler-toolbar-toggle');if(c){el.style.cssText='animation:none!important;transform:translateX(calc(100% + 44px))';tog.dataset.collapsed='true';}el.setAttribute('data-theme',theme);tog.setAttribute('data-theme',theme);})();</script>
          <script src="#{Profiler::Assets.url("profiler-toolbar.js")}" defer#{nonce_attr}></script>
        HTML
      end

      # The token as a JavaScript string literal that cannot close the <script> element.
      def js_token
        ERB::Util.json_escape(@token.to_s.to_json)
      end

      def nonce_attr
        @nonce ? " nonce=\"#{ERB::Util.html_escape(@nonce)}\"" : ""
      end

      # Thermal design system, self-contained CSS for the injected toolbar.
      # Variables are defined on #profiler-toolbar to avoid polluting the host app.
      def self.build_toolbar_styles
        <<~'CSS'
          .profiler-root {
            --pf-bg:         #080b10;
            --pf-surface:    #0d1117;
            --pf-raised:     #131920;
            --pf-text:       #eef2f7;
            --pf-muted:      #4d6170;
            --pf-amber:      #f59e0b;
            --pf-amber-h:    #fbbf24;
            --pf-amber-bg:   rgba(245,158,11,.08);
            --pf-amber-glow: rgba(245,158,11,.2);
            --pf-success:    #22c55e;
            --pf-warning:    #fb923c;
            --pf-error:      #f87171;
            --pf-info:       #60a5fa;
            --pf-border:     rgba(255,255,255,.06);
            --pf-border-s:   rgba(255,255,255,.11);
            --pf-mono:       'JetBrains Mono','SF Mono','Fira Code',monospace;
            --pf-tf:         140ms cubic-bezier(.4,0,.2,1);
            --pf-tb:         240ms cubic-bezier(.4,0,.2,1);
          }
          /* ── Light theme ─────────────────────────────────────────────────── */
          .profiler-root[data-theme="light"] {
            --pf-bg:         #f5f3ef;
            --pf-surface:    #edeae3;
            --pf-raised:     #e3ded5;
            --pf-text:       #1c1410;
            --pf-muted:      #8a7a6e;
            --pf-amber:      #b45309;
            --pf-amber-h:    #92400e;
            --pf-amber-bg:   rgba(180,83,9,.07);
            --pf-amber-glow: rgba(180,83,9,.18);
            --pf-success:    #15803d;
            --pf-warning:    #c2410c;
            --pf-error:      #dc2626;
            --pf-info:       #1d4ed8;
            --pf-border:     rgba(28,20,16,.08);
            --pf-border-s:   rgba(28,20,16,.18);
          }
          #profiler-toolbar {
            position: fixed;
            bottom: 0; left: 0; right: 44px;
            min-height: 44px;
            background: linear-gradient(180deg, var(--pf-surface) 0%, var(--pf-bg) 100%);
            border-top: 1px solid var(--pf-border-s);
            z-index: 999999;
            font-family: var(--pf-mono);
            font-size: 11px;
            color: var(--pf-muted);
            animation: pfIn 320ms cubic-bezier(.4,0,.2,1) both;
          }
          /* ── Slide-in animation ──────────────────────────────────────────── */
          @keyframes pfIn {
            from { transform: translateY(100%); opacity: 0; }
            to   { transform: translateY(0);    opacity: 1; }
          }
          @keyframes pfSpin { to { transform: rotate(360deg); } }
          #profiler-toolbar .profiler-spinner { display: inline-block; animation: pfSpin 1s linear infinite; }
          @keyframes pfPop {
            0%   { transform: scaleX(1);    }
            15%  { transform: scaleX(1.18); }
            40%  { transform: scaleX(0.87); }
            65%  { transform: scaleX(1.08); }
            85%  { transform: scaleX(0.97); }
            100% { transform: scaleX(1);    }
          }
          /* ── Amber accent line ───────────────────────────────────────────── */
          #profiler-toolbar::before {
            content: '';
            position: absolute;
            top: -1px; left: 0; right: 0;
            height: 1px;
            background: linear-gradient(90deg, transparent 0%, #f59e0b 25%, #fbbf24 50%, #f59e0b 75%, transparent 100%);
            opacity: .55;
            transition: opacity 280ms;
          }
          /* ── Container ───────────────────────────────────────────────────── */
          #profiler-toolbar .profiler-toolbar-container {
            display: flex;
            flex-wrap: wrap;
            align-items: stretch;
            align-content: flex-start;
            min-height: 43px;
          }
          /* The items and links: one row that never wraps; the pin zone is its sibling. */
          #profiler-toolbar .profiler-toolbar-main {
            display: flex;
            flex: none;
            align-items: stretch;
            min-height: 43px;
          }
          /* ── Items ───────────────────────────────────────────────────────── */
          #profiler-toolbar .profiler-toolbar-item {
            position: relative;
            display: inline-flex;
            align-items: center;
            gap: 5px;
            padding: 0 13px;
            color: var(--pf-muted);
            text-decoration: none;
            white-space: nowrap;
            font-weight: 500;
            background: transparent;
            border: none;
            border-right: 1px solid var(--pf-border);
            font-family: var(--pf-mono);
            font-size: 11px;
            transition: color var(--pf-tf), background var(--pf-tf);
            cursor: default;
          }
          /* Amber bottom indicator, springy easing */
          #profiler-toolbar .profiler-toolbar-item::after {
            content: '';
            position: absolute;
            bottom: 0; left: 0; right: 0;
            height: 2px;
            background: var(--pf-amber);
            transform: scaleX(0);
            transform-origin: left;
            transition: transform 280ms cubic-bezier(.34,1.4,.64,1);
          }
          /* Hover: all interactive items */
          #profiler-toolbar a.profiler-toolbar-item,
          #profiler-toolbar .profiler-toolbar-hoverable { cursor: pointer; }

          #profiler-toolbar a.profiler-toolbar-item:hover,
          #profiler-toolbar .profiler-toolbar-hoverable:hover {
            color: var(--pf-text);
            background: var(--pf-amber-bg);
          }
          #profiler-toolbar a.profiler-toolbar-item:hover::after,
          #profiler-toolbar .profiler-toolbar-hoverable:hover::after { transform: scaleX(1); }

          /* Severity underline colors */
          #profiler-toolbar .profiler-text--error::after   { background: var(--pf-error); }
          #profiler-toolbar .profiler-text--warning::after { background: var(--pf-warning); }
          #profiler-toolbar .profiler-text--success::after { background: var(--pf-success); }
          #profiler-toolbar .profiler-text--info::after    { background: var(--pf-info); }

          /* Semantic colors */
          #profiler-toolbar .profiler-text--success { color: var(--pf-success) !important; }
          #profiler-toolbar .profiler-text--warning { color: var(--pf-warning) !important; }
          #profiler-toolbar .profiler-text--error   { color: var(--pf-error)   !important; }
          #profiler-toolbar .profiler-text--info    { color: var(--pf-info)    !important; }
          #profiler-toolbar .profiler-text--accent  { color: var(--pf-amber)   !important; }
          #profiler-toolbar .profiler-text--muted   { color: var(--pf-muted)   !important; }

          /* Logo link */
          #profiler-toolbar .profiler-toolbar-logo {
            border-right: 1px solid var(--pf-border) !important;
            color: var(--pf-amber);
            font-weight: 600;
            letter-spacing: .02em;
            display: inline-flex;
            align-items: center;
            gap: 6px;
          }
          #profiler-toolbar .profiler-toolbar-logo-mark { flex: none; display: block; }
          #profiler-toolbar .profiler-toolbar-logo:hover { color: var(--pf-amber-h); }

          /* Error state: the profile could not be loaded, or a component failed. */
          #profiler-toolbar .profiler-toolbar-error {
            display: inline-flex;
            align-items: center;
            gap: 10px;
            padding: 0 13px;
          }
          #profiler-toolbar .profiler-toolbar-retry {
            font-family: var(--pf-mono);
            font-size: 11px;
            color: var(--pf-amber);
            background: transparent;
            border: 1px solid var(--pf-border-s);
            border-radius: 3px;
            padding: 2px 8px;
            cursor: pointer;
          }
          #profiler-toolbar .profiler-toolbar-retry:hover:not(:disabled) { color: var(--pf-amber-h); background: var(--pf-amber-bg); }
          #profiler-toolbar .profiler-toolbar-retry:disabled { cursor: default; opacity: .6; }

          /* ── Toggle button (fixed, always visible) ───────────────────────── */
          #profiler-toolbar-toggle {
            position: fixed;
            bottom: 0; right: 0;
            width: 44px; height: 44px;
            display: flex; align-items: center; justify-content: center;
            cursor: pointer;
            background: linear-gradient(180deg, var(--pf-surface) 0%, var(--pf-bg) 100%);
            border: none;
            border-top: 1px solid var(--pf-border-s);
            border-left: 1px solid var(--pf-border);
            color: var(--pf-muted);
            font-family: var(--pf-mono);
            font-size: 13px;
            z-index: 1000000;
            border-radius: 0;
            transition: color var(--pf-tf), background var(--pf-tf);
          }
          #profiler-toolbar-toggle:hover {
            color: var(--pf-amber);
            animation: pfPop 380ms ease-out both;
            transform: none;
          }
          #profiler-toolbar-toggle .profiler-toggle-icon {
            display: inline-block;
            transition: transform 280ms cubic-bezier(.4,0,.2,1);
          }
          #profiler-toolbar-toggle[data-collapsed="true"] .profiler-toggle-icon {
            transform: scaleX(-1);
          }

          /* ── Hoverable wrapper ───────────────────────────────────────────── */
          #profiler-toolbar .profiler-toolbar-hoverable { position: relative; }

          /* ── Panel (CSS-driven visibility) ───────────────────────────────── */
          #profiler-toolbar .profiler-toolbar-panel {
            position: absolute;
            bottom: calc(100% + 12px);
            left: 50%;
            transform: translateX(-50%);
            min-width: 300px;
            max-width: 420px;
            background: var(--pf-surface);
            border: 1px solid var(--pf-border-s);
            border-radius: 10px;
            box-shadow: 0 12px 40px rgba(0,0,0,.7), 0 0 0 1px var(--pf-amber-glow);
            z-index: 1000000;
            overflow: hidden;
            /* Hidden state */
            opacity: 0;
            visibility: hidden;
            pointer-events: none;
            transition:
              opacity    160ms cubic-bezier(.4,0,.2,1),
              visibility 0s   linear 160ms;
          }
          #profiler-toolbar .profiler-toolbar-panel.is-visible {
            opacity: 1;
            visibility: visible;
            pointer-events: auto;
            transition:
              opacity    160ms cubic-bezier(.4,0,.2,1),
              visibility 0s;
          }
          /* Amber top bar on panel */
          #profiler-toolbar .profiler-toolbar-panel::before {
            content: '';
            position: absolute;
            top: 0; left: 0; right: 0;
            height: 2px;
            background: linear-gradient(90deg, #f59e0b, #fbbf24);
          }
          /* Arrow */
          #profiler-toolbar .profiler-toolbar-panel::after {
            content: '';
            position: absolute;
            top: 100%; left: 50%;
            transform: translateX(-50%);
            border: 6px solid transparent;
            border-top-color: var(--pf-border-s);
          }
          #profiler-toolbar .profiler-toolbar-panel-large { min-width: 420px; max-width: 560px; }

          /* ── Panel header ────────────────────────────────────────────────── */
          #profiler-toolbar .profiler-toolbar-panel-header {
            display: flex;
            align-items: center;
            justify-content: space-between;
            padding: 10px 14px 9px;
            font-size: 10px;
            font-weight: 700;
            letter-spacing: .12em;
            text-transform: uppercase;
            color: var(--pf-amber);
            background: var(--pf-amber-bg);
            border-bottom: 1px solid var(--pf-border);
            font-family: var(--pf-mono);
          }
          #profiler-toolbar .profiler-float-right {
            color: var(--pf-muted);
            font-weight: 400;
            text-transform: none;
            letter-spacing: 0;
            font-size: 10px;
          }

          /* ── Panel content ───────────────────────────────────────────────── */
          #profiler-toolbar .profiler-toolbar-panel-content {
            padding: 8px 14px 12px;
            max-height: 380px;
            overflow-y: auto;
            font-size: 11px;
            font-family: var(--pf-mono);
            scrollbar-width: thin;
            scrollbar-color: var(--pf-border-s) transparent;
          }
          #profiler-toolbar .profiler-toolbar-panel-content::-webkit-scrollbar { width: 4px; }
          #profiler-toolbar .profiler-toolbar-panel-content::-webkit-scrollbar-thumb {
            background: var(--pf-border-s);
            border-radius: 99px;
          }

          /* ── Panel rows ──────────────────────────────────────────────────── */
          #profiler-toolbar .profiler-toolbar-panel-row {
            display: flex;
            justify-content: space-between;
            align-items: baseline;
            padding: 6px 0;
            border-bottom: 1px solid var(--pf-border);
            gap: 12px;
          }
          #profiler-toolbar .profiler-toolbar-panel-row:last-child { border-bottom: none; }
          #profiler-toolbar .profiler-toolbar-panel-row span {
            color: var(--pf-muted);
            font-size: 10px;
            flex-shrink: 0;
          }
          #profiler-toolbar .profiler-toolbar-panel-row strong {
            color: var(--pf-text);
            font-weight: 600;
            text-align: right;
            font-variant-numeric: tabular-nums;
            word-break: break-all;
          }

          /* ── Section header ──────────────────────────────────────────────── */
          #profiler-toolbar .profiler-section__header {
            font-size: 9px;
            font-weight: 700;
            letter-spacing: .12em;
            text-transform: uppercase;
            color: var(--pf-amber);
            padding: 10px 0 4px;
            border-bottom: 1px solid rgba(245,158,11,.18);
            margin-bottom: 6px;
            font-family: var(--pf-mono);
          }
          #profiler-toolbar .profiler-section__header:first-child { padding-top: 4px; }

          /* ── Query cards ─────────────────────────────────────────────────── */
          #profiler-toolbar .profiler-toolbar-panel-query {
            padding: 7px 10px;
            background: var(--pf-raised);
            border: 1px solid var(--pf-border);
            border-radius: 5px;
            margin-bottom: 5px;
            transition: border-color var(--pf-tf);
          }
          #profiler-toolbar .profiler-toolbar-panel-query:last-child { margin-bottom: 0; }
          #profiler-toolbar .profiler-toolbar-panel-query:hover { border-color: var(--pf-border-s); }
          #profiler-toolbar .profiler-toolbar-panel-query-slow {
            border-left: 2px solid var(--pf-error);
            background: rgba(248,113,113,.05);
          }
          #profiler-toolbar .profiler-toolbar-panel-query code {
            display: block;
            overflow: hidden;
            text-overflow: ellipsis;
            white-space: nowrap;
            color: var(--pf-info);
            font-size: 10px;
            line-height: 1.5;
            margin-top: 4px;
            font-family: var(--pf-mono);
            background: none;
            padding: 0;
            border: none;
          }

          /* ── More hint ───────────────────────────────────────────────────── */
          #profiler-toolbar .profiler-more {
            text-align: center;
            padding: 7px;
            color: var(--pf-muted);
            font-size: 10px;
            letter-spacing: .05em;
            border-top: 1px dashed var(--pf-border);
            margin-top: 6px;
          }

          /* ── Ajax cards ──────────────────────────────────────────────────── */
          #profiler-toolbar .profiler-ajax-card {
            background: var(--pf-raised);
            border: 1px solid var(--pf-border);
            border-radius: 5px;
            padding: 6px 8px;
            margin-bottom: 4px;
            transition: border-color var(--pf-tf);
          }
          #profiler-toolbar .profiler-ajax-card:hover { border-color: var(--pf-border-s); }
          #profiler-toolbar .profiler-ajax-card--success { border-left: 2px solid var(--pf-success); }
          #profiler-toolbar .profiler-ajax-card--error   { border-left: 2px solid var(--pf-error); }
          #profiler-toolbar .profiler-ajax-card__row {
            display: flex;
            justify-content: space-between;
            align-items: center;
            gap: 8px;
          }

          /* ── Dump cards ──────────────────────────────────────────────────── */
          #profiler-toolbar .profiler-dump-card {
            background: var(--pf-raised);
            border: 1px solid var(--pf-border);
            border-radius: 5px;
            padding: 6px 8px;
            margin-bottom: 4px;
          }
          #profiler-toolbar .profiler-dump-card__header {
            display: flex;
            justify-content: space-between;
            margin-bottom: 4px;
          }

          /* ── Badges ──────────────────────────────────────────────────────── */
          #profiler-toolbar .badge {
            display: inline-flex;
            align-items: center;
            padding: 1px 6px;
            border-radius: 4px;
            font-size: 9px;
            font-weight: 700;
            letter-spacing: .05em;
            font-family: var(--pf-mono);
            background: var(--pf-raised);
            color: var(--pf-muted);
          }
          #profiler-toolbar .badge-info    { background: rgba(96,165,250,.1);   color: var(--pf-info); }
          #profiler-toolbar .badge-success { background: rgba(34,197,94,.1);    color: var(--pf-success); }
          #profiler-toolbar .badge-warning { background: rgba(251,146,60,.1);   color: var(--pf-warning); }
          #profiler-toolbar .badge-error   { background: rgba(248,113,113,.1);  color: var(--pf-error); }

          /* ── Utilities ───────────────────────────────────────────────────── */
          #profiler-toolbar .profiler-flex           { display: flex; }
          #profiler-toolbar .profiler-flex--between  { justify-content: space-between; }
          #profiler-toolbar .profiler-flex--gap-2    { gap: 8px; }
          #profiler-toolbar .profiler-mb-1           { margin-bottom: 4px; }
          #profiler-toolbar .profiler-mb-2           { margin-bottom: 8px; }
          #profiler-toolbar .profiler-mt-3           { margin-top: 12px; }
          #profiler-toolbar .profiler-text--xs       { font-size: 10px !important; }
          #profiler-toolbar .profiler-text--sm       { font-size: 11px !important; }
          #profiler-toolbar .profiler-text--mono     { font-family: var(--pf-mono) !important; }
          #profiler-toolbar .profiler-text--uppercase { text-transform: uppercase; letter-spacing: .08em; }
          #profiler-toolbar .profiler-text--truncate { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }

          /* ── Pins ────────────────────────────────────────────────────────────
             Mirrors the PINS section of app/assets/stylesheets/profiler/_toolbar.scss
             with the --pf-* variables of this stylesheet; a spec keeps the two in step. */
          #profiler-toolbar .profiler-pinbar {
            display: flex;
            flex: 1 1 320px;
            flex-wrap: wrap;
            align-items: center;
            align-content: center;
            gap: 4px 6px;
            min-width: 0;
            min-height: 43px;
            box-sizing: border-box;
            padding: 3px 10px;
            border-left: 1px solid var(--pf-border-s);
            border-right: 1px solid var(--pf-border);
          }
          #profiler-toolbar .profiler-pin {
            position: relative;
            display: inline-flex;
            align-items: center;
            gap: 5px;
            padding: 2px 4px 2px 8px;
            max-width: 280px;
            box-sizing: border-box;
            white-space: nowrap;
            color: var(--pf-text);
            background: var(--pf-raised);
            border: 1px solid var(--pf-border);
            border-radius: 9999px;
          }
          #profiler-toolbar .profiler-pin.is-absent { opacity: .55; }
          #profiler-toolbar .profiler-pin.is-absent .profiler-pin-value { font-style: italic; color: var(--pf-muted); }
          #profiler-toolbar .profiler-pin.is-overridden { border-color: var(--pf-amber-glow); }
          #profiler-toolbar .profiler-pin.has-error { border-color: var(--pf-error); }
          #profiler-toolbar .profiler-pin.is-stale { border-style: dashed; border-color: var(--pf-error); }
          #profiler-toolbar .profiler-pin-label {
            max-width: 120px;
            overflow: hidden;
            text-overflow: ellipsis;
            color: var(--pf-muted);
            font-size: 10px;
          }
          #profiler-toolbar .profiler-pin-value {
            max-width: 120px;
            overflow: hidden;
            text-overflow: ellipsis;
            font-weight: 600;
            font-family: inherit;
            font-size: inherit;
          }
          #profiler-toolbar .profiler-pin-edit,
          #profiler-toolbar .profiler-pin-switch,
          #profiler-toolbar .profiler-pin-remove,
          #profiler-toolbar .profiler-pin-reset,
          #profiler-toolbar .profiler-pin-refresh,
          #profiler-toolbar .profiler-pin-button {
            appearance: none;
            -webkit-appearance: none;
            background: transparent;
            border: none;
            border-radius: 0;
            box-shadow: none;
            color: inherit;
            cursor: pointer;
            font: inherit;
            margin: 0;
            padding: 0;
          }
          #profiler-toolbar .profiler-pin-edit:focus-visible,
          #profiler-toolbar .profiler-pin-switch:focus-visible,
          #profiler-toolbar .profiler-pin-remove:focus-visible,
          #profiler-toolbar .profiler-pin-reset:focus-visible,
          #profiler-toolbar .profiler-pin-refresh:focus-visible,
          #profiler-toolbar .profiler-pin-button:focus-visible {
            outline: 2px solid var(--pf-amber);
            outline-offset: 1px;
          }
          #profiler-toolbar .profiler-pin-edit:disabled,
          #profiler-toolbar .profiler-pin-switch:disabled,
          #profiler-toolbar .profiler-pin-remove:disabled,
          #profiler-toolbar .profiler-pin-reset:disabled,
          #profiler-toolbar .profiler-pin-refresh:disabled,
          #profiler-toolbar .profiler-pin-button:disabled { cursor: not-allowed; opacity: .5; }
          #profiler-toolbar .profiler-pin-edit { border-bottom: 1px dashed var(--pf-border-s); }
          #profiler-toolbar .profiler-pin-edit:hover { color: var(--pf-amber); }
          #profiler-toolbar .profiler-pin-switch { display: inline-flex; align-items: center; gap: 4px; }
          #profiler-toolbar .profiler-pin-switch-knob {
            position: relative;
            width: 22px;
            height: 12px;
            border-radius: 9999px;
            background: var(--pf-border-s);
            transition: background var(--pf-tf);
          }
          #profiler-toolbar .profiler-pin-switch-knob::after {
            content: '';
            position: absolute;
            top: 2px;
            left: 2px;
            width: 8px;
            height: 8px;
            border-radius: 50%;
            background: var(--pf-text);
            transition: transform var(--pf-tf);
          }
          #profiler-toolbar .profiler-pin-switch.is-on .profiler-pin-switch-knob { background: var(--pf-success); }
          #profiler-toolbar .profiler-pin-switch.is-on .profiler-pin-switch-knob::after { transform: translateX(10px); }
          #profiler-toolbar .profiler-pin-input {
            width: 120px;
            box-sizing: border-box;
            padding: 0 4px;
            font: inherit;
            color: var(--pf-text);
            background: var(--pf-surface);
            border: 1px solid var(--pf-amber);
            border-radius: 3px;
          }
          #profiler-toolbar .profiler-pin-input:focus-visible { outline: 2px solid var(--pf-amber); outline-offset: 1px; }
          #profiler-toolbar .profiler-pin-badge {
            color: var(--pf-amber);
            background: var(--pf-amber-bg);
            border-radius: 3px;
            padding: 0 4px;
            font-size: 9px;
            text-transform: uppercase;
            letter-spacing: .04em;
          }
          #profiler-toolbar .profiler-pin-remove,
          #profiler-toolbar .profiler-pin-reset,
          #profiler-toolbar .profiler-pin-refresh {
            display: inline-flex;
            align-items: center;
            justify-content: center;
            flex-shrink: 0;
            box-sizing: border-box;
            width: 16px;
            height: 16px;
            border-radius: 50%;
            color: var(--pf-muted);
            line-height: 1;
          }
          #profiler-toolbar .profiler-pin-remove:hover,
          #profiler-toolbar .profiler-pin-reset:hover,
          #profiler-toolbar .profiler-pin-refresh:hover { color: var(--pf-text); background: var(--pf-border); }
          #profiler-toolbar .profiler-pin-error {
            position: absolute;
            bottom: 100%;
            left: 0;
            z-index: 2;
            margin-bottom: 6px;
            padding: 2px 6px;
            max-width: 280px;
            white-space: normal;
            font-size: 10px;
            color: var(--pf-error);
            background: var(--pf-surface);
            border: 1px solid var(--pf-error);
            border-radius: 3px;
            box-shadow: 0 4px 12px rgba(0,0,0,.4);
          }
          #profiler-toolbar .profiler-pin-row { align-items: center; }
          #profiler-toolbar .profiler-pin-button {
            display: inline-flex;
            margin-left: auto;
            padding: 2px;
            color: var(--pf-muted);
            border-radius: 3px;
            flex-shrink: 0;
          }
          #profiler-toolbar .profiler-pin-button:hover,
          #profiler-toolbar .profiler-pin-button.is-pinned { color: var(--pf-amber); }
          #profiler-toolbar .profiler-pin-name { overflow: hidden; text-overflow: ellipsis; max-width: 45%; }
          #profiler-toolbar .profiler-pin-envvalue {
            min-width: 0;
            overflow: hidden;
            text-overflow: ellipsis;
            font-family: var(--pf-mono);
            font-size: 10px;
          }
          #profiler-toolbar .profiler-pin-filter {
            width: 100%;
            box-sizing: border-box;
            margin: 4px 0 6px;
            padding: 3px 6px;
            font: inherit;
            color: var(--pf-text);
            background: var(--pf-surface);
            border: 1px solid var(--pf-border-s);
            border-radius: 3px;
          }
          #profiler-toolbar .profiler-pin-filter:focus-visible { outline: 2px solid var(--pf-amber); outline-offset: 1px; }
          #profiler-toolbar .profiler-pin-note { padding: 4px 0; font-size: 10px; color: var(--pf-muted); }
        CSS
      end
    end
  end
end
