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
          <button id="profiler-toolbar-toggle" class="profiler-root" type="button" aria-label="Collapse the bar" aria-expanded="true" aria-keyshortcuts="Alt+P">
            <span class="profiler-toggle-dot" aria-hidden="true"></span>
            <svg class="profiler-toggle-icon" viewBox="0 0 16 14" width="16" height="14" aria-hidden="true" focusable="false" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><rect x="1" y="1" width="14" height="12" rx="2.5"/><path d="M8.5 1v12"/><path d="M10.7 4.8l2.2 2.2-2.2 2.2"/></svg>
            <svg class="profiler-toggle-logo" viewBox="24 32 80 64" width="16" height="13" aria-hidden="true" focusable="false"><g fill="currentColor"><rect x="24" y="32" width="80" height="16"/><rect x="32" y="56" width="40" height="16"/><rect x="48" y="80" width="48" height="16"/></g></svg>
            <span class="profiler-toggle-tip" aria-hidden="true"><span class="profiler-toggle-tip-close">Collapse the bar</span><span class="profiler-toggle-tip-open">Open the bar</span><kbd>Alt+P</kbd></span>
          </button>
          <script#{nonce_attr}>(function(){function g(k){try{return localStorage.getItem(k)}catch(e){return null}}var c=g('profiler-toolbar-collapsed')==='true',t=g('profiler-theme'),theme=t==='light'?'light':t==='dark'?'dark':(window.matchMedia('(prefers-color-scheme:light)').matches?'light':'dark'),el=document.getElementById('profiler-toolbar'),tog=document.getElementById('profiler-toolbar-toggle');if(c){el.style.cssText='animation:none!important;transform:translateX(calc(100% + 44px))';tog.dataset.collapsed='true';tog.setAttribute('aria-label','Open the bar');tog.setAttribute('aria-expanded','false');}el.setAttribute('data-theme',theme);tog.setAttribute('data-theme',theme);})();</script>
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
            --pf-dim:        #7d93a4;
            --pf-amber:      #f59e0b;
            --pf-amber-h:    #fbbf24;
            --pf-amber-bg:   rgba(245,158,11,.08);
            --pf-amber-glow: rgba(245,158,11,.2);
            --pf-success:    #22c55e;
            --pf-warning:    #fb923c;
            --pf-error:      #f87171;
            --pf-error-fg:   #f87171;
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
            --pf-dim:        #6b5d52;
            --pf-amber:      #b45309;
            --pf-amber-h:    #92400e;
            --pf-amber-bg:   rgba(180,83,9,.07);
            --pf-amber-glow: rgba(180,83,9,.18);
            --pf-success:    #15803d;
            --pf-warning:    #c2410c;
            --pf-error:      #dc2626;
            --pf-error-fg:   #b91c1c;
            --pf-info:       #1d4ed8;
            --pf-border:     rgba(28,20,16,.08);
            --pf-border-s:   rgba(28,20,16,.18);
          }
          #profiler-toolbar {
            position: fixed;
            bottom: 0; left: 0; right: 0;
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
            box-sizing: border-box;
            padding-right: 22px;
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

          /* ── Handle: the edge of the bar, fixed to the right, as high as the bar ──
             Its height is set by the script (--pf-bar-h) since the bar grows when the pin zone
             wraps; 44px is the bar without pins. Collapsed, it becomes the tab. */
          #profiler-toolbar-toggle {
            position: fixed;
            bottom: 0; right: 0;
            box-sizing: border-box;
            width: 22px;
            height: var(--pf-bar-h, 44px);
            margin: 0;
            padding: 0;
            display: flex; align-items: center; justify-content: center;
            cursor: pointer;
            background: var(--pf-surface);
            border: none;
            border-left: 1px solid var(--pf-border-s);
            border-radius: 0;
            box-shadow: none;
            color: var(--pf-dim);
            font-family: var(--pf-mono);
            font-size: 11px;
            font-weight: 500;
            line-height: 1.4;
            letter-spacing: 0;
            text-transform: none;
            z-index: 1000000;
            transition: width 160ms cubic-bezier(.4,0,.2,1), color var(--pf-tf), background var(--pf-tf);
          }
          #profiler-toolbar-toggle:hover,
          #profiler-toolbar-toggle:focus-visible {
            width: 30px;
            color: var(--pf-amber);
            background: var(--pf-raised);
          }
          #profiler-toolbar-toggle:focus-visible { outline: 2px solid var(--pf-amber); outline-offset: -2px; }
          #profiler-toolbar-toggle .profiler-toggle-icon { display: block; flex: none; }
          #profiler-toolbar-toggle .profiler-toggle-logo { display: none; flex: none; color: var(--pf-amber); }
          /* The tab: what is left of the bar when it is collapsed. */
          #profiler-toolbar-toggle[data-collapsed="true"] {
            height: 56px;
            border-top: 1px solid var(--pf-border-s);
            border-radius: 6px 0 0 0;
          }
          #profiler-toolbar-toggle[data-collapsed="true"] .profiler-toggle-icon { display: none; }
          #profiler-toolbar-toggle[data-collapsed="true"] .profiler-toggle-logo { display: block; }
          /* Status dot of the tab, set by the bundle from the profile of the page. */
          #profiler-toolbar-toggle .profiler-toggle-dot {
            display: none;
            position: absolute;
            top: 9px; left: 50%;
            width: 6px; height: 6px;
            margin-left: -3px;
            border-radius: 50%;
          }
          #profiler-toolbar-toggle[data-collapsed="true"][data-state] .profiler-toggle-dot { display: block; }
          #profiler-toolbar-toggle[data-state="ok"] .profiler-toggle-dot { background: var(--pf-success); }
          #profiler-toolbar-toggle[data-state="warning"] .profiler-toggle-dot { background: var(--pf-warning); }
          #profiler-toolbar-toggle[data-state="error"] .profiler-toggle-dot { background: var(--pf-error); }
          /* Tooltip: on hover and on keyboard focus, never on the title attribute alone. */
          #profiler-toolbar-toggle .profiler-toggle-tip {
            position: absolute;
            right: 0;
            bottom: calc(100% + 8px);
            padding: 4px 8px;
            white-space: nowrap;
            color: var(--pf-text);
            background: var(--pf-raised);
            border: 1px solid var(--pf-border-s);
            border-radius: 4px;
            opacity: 0;
            visibility: hidden;
            pointer-events: none;
            transition: opacity var(--pf-tf), visibility var(--pf-tf);
          }
          #profiler-toolbar-toggle:hover .profiler-toggle-tip,
          #profiler-toolbar-toggle:focus-visible .profiler-toggle-tip { opacity: 1; visibility: visible; }
          #profiler-toolbar-toggle .profiler-toggle-tip-open { display: none; }
          #profiler-toolbar-toggle[data-collapsed="true"] .profiler-toggle-tip-open { display: inline; }
          #profiler-toolbar-toggle[data-collapsed="true"] .profiler-toggle-tip-close { display: none; }
          #profiler-toolbar-toggle .profiler-toggle-tip kbd {
            margin-left: 8px;
            padding: 1px 5px;
            font: inherit;
            font-size: 10px;
            color: var(--pf-dim);
            background: var(--pf-surface);
            border: 1px solid var(--pf-border-s);
            border-radius: 3px;
          }
          @media (prefers-reduced-motion: reduce) {
            #profiler-toolbar-toggle,
            #profiler-toolbar-toggle .profiler-toggle-tip { transition: none; }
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
             with the --pf-* variables of this stylesheet; a spec keeps the two in step.
             Flat cells like the bar above: text, hairlines, no pills. --pf-dim and
             --pf-error-fg are the muted and error text colors that keep 4.5:1 on --pf-bg. */
          #profiler-toolbar .profiler-pinbar {
            display: flex;
            flex: 1 1 320px;
            flex-wrap: wrap;
            align-items: stretch;
            align-content: center;
            gap: 0;
            min-width: 0;
            min-height: 32px;
            box-sizing: border-box;
            padding: 0 12px 0 10px;
            background: var(--pf-bg);
            border-top: 1px solid var(--pf-border);
            border-left: 1px solid var(--pf-border-s);
          }
          #profiler-toolbar .profiler-pinbar-title {
            display: inline-flex;
            align-items: center;
            padding: 0 12px 0 2px;
            font-size: 9px;
            letter-spacing: .12em;
            text-transform: uppercase;
            color: var(--pf-dim);
          }
          #profiler-toolbar .profiler-pinbar-add {
            display: inline-flex;
            align-items: center;
            margin-left: auto;
            min-height: 24px;
            align-self: center;
            padding: 0 6px;
            font-size: 10px;
            color: var(--pf-dim);
            text-decoration: none;
            white-space: nowrap;
          }
          #profiler-toolbar .profiler-pinbar-add:hover { color: var(--pf-text); }
          #profiler-toolbar .profiler-pinbar-add:focus-visible { outline: 2px solid var(--pf-amber); outline-offset: -2px; }
          #profiler-toolbar .profiler-pin {
            position: relative;
            display: inline-flex;
            align-items: center;
            gap: 5px;
            min-height: 32px;
            padding: 0 10px;
            max-width: 280px;
            box-sizing: border-box;
            white-space: nowrap;
            color: var(--pf-text);
            background: transparent;
            border-right: 1px solid var(--pf-border);
            border-bottom: 2px solid transparent;
          }
          #profiler-toolbar .profiler-pin.is-absent .profiler-pin-label { color: var(--pf-dim); }
          #profiler-toolbar .profiler-pin.is-absent .profiler-pin-value { font-style: italic; font-weight: 400; color: var(--pf-dim); }
          #profiler-toolbar .profiler-pin.has-error { max-width: 520px; border-bottom-color: var(--pf-error-fg); }
          #profiler-toolbar .profiler-pin.is-stale { border-bottom: 2px dotted var(--pf-error-fg); }
          #profiler-toolbar .profiler-pin.is-stale .profiler-pin-value { font-style: italic; }
          #profiler-toolbar .profiler-pin-label {
            max-width: 120px;
            overflow: hidden;
            text-overflow: ellipsis;
            color: var(--pf-dim);
            font-size: 10px;
          }
          #profiler-toolbar .profiler-pin-value {
            max-width: 120px;
            overflow: hidden;
            text-overflow: ellipsis;
            font-weight: 700;
            font-family: inherit;
            font-size: 11px;
          }
          /* A slow value keeps its alert color, without bold. */
          #profiler-toolbar .profiler-pinbar .profiler-pin-value.profiler-text--error,
          #profiler-toolbar .profiler-pinbar .profiler-pin-value.profiler-text--warning { font-weight: 400; }
          #profiler-toolbar .profiler-pinbar .profiler-text--error { color: var(--pf-error-fg) !important; }
          #profiler-toolbar .profiler-pin-dot {
            flex: none;
            width: 6px;
            height: 6px;
            border-radius: 50%;
            background: var(--pf-amber);
          }
          #profiler-toolbar .profiler-pin-sr {
            position: absolute;
            width: 1px;
            height: 1px;
            margin: -1px;
            padding: 0;
            overflow: hidden;
            clip: rect(0 0 0 0);
            white-space: nowrap;
            border: 0;
          }
          #profiler-toolbar .profiler-pin-tag {
            font-size: 9px;
            letter-spacing: .04em;
            text-transform: uppercase;
            color: var(--pf-dim);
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
          #profiler-toolbar .profiler-pin-edit,
          #profiler-toolbar .profiler-pin-switch { display: inline-flex; align-items: center; min-height: 24px; }
          #profiler-toolbar .profiler-pin-edit { border-bottom: 1px dashed var(--pf-border-s); }
          #profiler-toolbar .profiler-pin-edit:hover { color: var(--pf-amber); }
          #profiler-toolbar .profiler-pin-switch { gap: 4px; }
          #profiler-toolbar .profiler-pin-switch-knob {
            position: relative;
            width: 18px;
            height: 10px;
            border-radius: 9999px;
            background: var(--pf-border-s);
            transition: background var(--pf-tf);
          }
          #profiler-toolbar .profiler-pin-switch-knob::after {
            content: '';
            position: absolute;
            top: 2px;
            left: 2px;
            width: 6px;
            height: 6px;
            border-radius: 50%;
            background: var(--pf-text);
            transition: transform var(--pf-tf);
          }
          #profiler-toolbar .profiler-pin-switch.is-on .profiler-pin-switch-knob { background: var(--pf-success); }
          #profiler-toolbar .profiler-pin-switch.is-on .profiler-pin-switch-knob::after { transform: translateX(8px); }
          #profiler-toolbar .profiler-pin-input {
            width: 120px;
            box-sizing: border-box;
            padding: 0 4px;
            min-height: 24px;
            font: inherit;
            color: var(--pf-text);
            background: var(--pf-surface);
            border: 1px solid var(--pf-amber);
            border-radius: 3px;
          }
          #profiler-toolbar .profiler-pin-input:focus-visible { outline: 2px solid var(--pf-amber); outline-offset: 1px; }
          /* Actions: folded away until the pin is hovered or holds the focus; always there on a
             screen without hover. The refresh stays, it is the way out of a stale value. */
          #profiler-toolbar .profiler-pin-remove,
          #profiler-toolbar .profiler-pin-reset,
          #profiler-toolbar .profiler-pin-refresh {
            display: inline-flex;
            align-items: center;
            justify-content: center;
            flex-shrink: 0;
            box-sizing: border-box;
            width: 0;
            height: 24px;
            margin-left: -5px;
            overflow: hidden;
            opacity: 0;
            color: var(--pf-dim);
            line-height: 1;
            transition: width 120ms, opacity 120ms, margin-left 120ms;
          }
          #profiler-toolbar .profiler-pin:hover .profiler-pin-remove,
          #profiler-toolbar .profiler-pin:hover .profiler-pin-reset,
          #profiler-toolbar .profiler-pin:focus-within .profiler-pin-remove,
          #profiler-toolbar .profiler-pin:focus-within .profiler-pin-reset,
          #profiler-toolbar .profiler-pin-refresh {
            width: 24px;
            margin-left: 0;
            opacity: 1;
          }
          #profiler-toolbar .profiler-pin-remove:hover,
          #profiler-toolbar .profiler-pin-reset:hover,
          #profiler-toolbar .profiler-pin-refresh:hover { color: var(--pf-text); background: var(--pf-border); }
          @media (hover: none) {
            #profiler-toolbar .profiler-pin-remove,
            #profiler-toolbar .profiler-pin-reset {
              width: 24px;
              margin-left: 0;
              opacity: 1;
            }
          }
          @media (prefers-reduced-motion: reduce) {
            #profiler-toolbar .profiler-pin-remove,
            #profiler-toolbar .profiler-pin-reset,
            #profiler-toolbar .profiler-pin-refresh,
            #profiler-toolbar .profiler-pin-switch-knob,
            #profiler-toolbar .profiler-pin-switch-knob::after { transition: none; }
          }
          #profiler-toolbar .profiler-pin-error {
            max-width: 220px;
            overflow: hidden;
            text-overflow: ellipsis;
            white-space: nowrap;
            font-size: 10px;
            color: var(--pf-error-fg);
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
