# frozen_string_literal: true

require "spec_helper"

RSpec.describe Profiler::Middleware::ToolbarInjector do
  before do
    Profiler.configure do |c|
      c.track_ajax = false
    end
  end

  let(:token) { "abc123token" }

  describe "#inject" do
    context "when body contains </body>" do
      let(:html) { "<html><body><h1>Hello</h1></body></html>" }
      let(:injector) { described_class.new([html], token) }

      it "injects the toolbar div before </body>" do
        result = injector.inject
        content = result.join
        expect(content).to include('<div id="profiler-toolbar" class="profiler-root" data-token="abc123token">')
        expect(content).to include("</body>")
        expect(content.index("profiler-toolbar")).to be < content.index("</body>")
      end

      it "embeds the token in data-token attribute" do
        result = injector.inject
        expect(result.join).to include('data-token="abc123token"')
      end

      it "returns an array" do
        expect(injector.inject).to be_an(Array)
      end
    end

    context "when body has no </body>" do
      let(:html) { "<div>fragment</div>" }
      let(:injector) { described_class.new([html], token) }

      it "returns body unchanged" do
        result = injector.inject
        expect(result).to eq([html])
      end
    end

    context "with array body" do
      let(:injector) { described_class.new(["<html><body>", "</body></html>"], token) }

      it "joins parts and injects toolbar" do
        result = injector.inject
        expect(result.join).to include("profiler-toolbar")
      end
    end

    context "with the page as a String" do
      let(:injector) { described_class.new("<html><body>hi</body></html>", token) }

      it "injects the toolbar" do
        expect(injector.inject.join).to include("profiler-toolbar")
      end
    end

    # The middleware reads the page; the injector never iterates or closes a response body.
    context "with an Array of parts" do
      it "joins them" do
        result = described_class.new(["<html><body>", "hi</body></html>"], token).inject
        expect(result.join).to include("hi")
        expect(result.join).to include("profiler-toolbar")
      end
    end

    # A page can carry "</body>" elsewhere than in its closing tag: in a script string, a
    # style sheet or a comment, before or after the real one. Injected there, the toolbar's
    # own </script> would close the page's script and turn the rest of its string into live
    # markup, or the toolbar would sit in a comment.
    describe "choosing the </body>" do
      let(:alert) { %(</body><img src=x onerror=alert(1)>) }

      def inject(html)
        described_class.new([html], token).inject.join
      end

      def toolbar_before(content, marker)
        position = content.index('<div id="profiler-toolbar"')
        expect(position).not_to be_nil
        expect(position).to be < content.index(marker)
        position
      end

      it "skips one in a script string before the real one" do
        html = %(<html><body><script>var tpl = "#{alert}";</script><p>end</p></body></html>)
        content = inject(html)

        expect(content).to start_with(%(<html><body><script>var tpl = "#{alert}";</script><p>end</p>))
        expect(toolbar_before(content, "</body></html>")).to be > content.index("<p>end</p>")
      end

      it "skips one in a script placed after the real one" do
        html = %(<html><body><p>end</p></body><script>var tpl = "#{alert}";</script></html>)
        content = inject(html)

        toolbar_before(content, %(</body><script>var tpl))
        expect(content).to end_with(%(</body><script>var tpl = "#{alert}";</script></html>))
        expect(content.scan("onerror").size).to eq(1)
      end

      it "skips one in a comment closing the page" do
        html = %(<html><body><p>end</p></body></html>\n<!-- cached </body> -->)
        content = inject(html)

        toolbar_before(content, "</body></html>")
        expect(content).to end_with(%(</body></html>\n<!-- cached </body> -->))
      end

      it "skips one in a style sheet" do
        html = %(<html><head><style>/* </body> */ p { color: red }</style></head><body><p>end</p></body></html>)
        content = inject(html)

        expect(content).to start_with(%(<html><head><style>/* </body> */ p { color: red }</style></head><body><p>end</p>))
        toolbar_before(content, "</body></html>")
      end

      it "leaves the page alone when the only </body> is in a script or a comment" do
        html = %(<html><body><p>end</p><script>var tpl = "#{alert}";</script><!-- </body> -->)

        expect(inject(html)).to eq(html)
      end

      it "leaves the page alone when a script or a comment is never closed" do
        html = %(<html><body><p>end</p><script>var tpl = "</body>";)

        expect(inject(html)).to eq(html)
      end

      it "accepts a closing tag in upper case or with spaces" do
        content = inject(%(<html><body><p>end</p></BODY ></html>))

        toolbar_before(content, "</BODY ></html>")
      end

      it "does not take a <scripts> element or a </bodyx> tag for what they are not" do
        content = inject(%(<html><body><scripts></bodyx><p>end</p></body></html>))

        expect(toolbar_before(content, "</body></html>")).to be > content.index("<p>end</p>")
      end

      it "handles a page that is not valid UTF-8" do
        html = "<html><body><p>caf\xE9</p></body></html>".dup.force_encoding("UTF-8")
        content = inject(html)

        expect(content.b).to start_with("<html><body><p>caf\xE9</p>".b)
        toolbar_before(content.b, "</body></html>".b)
      end

      # A quoted attribute value is not markup: injected there, the toolbar's own quotes would
      # close the attribute and turn the rest of the value into live markup.
      it "skips one in a single-quoted attribute value after the real one" do
        html = %(<html><body><p>end</p></body><div title='#{alert}'></div></html>)
        content = inject(html)

        toolbar_before(content, %(</body><div title='))
        expect(content).to end_with(%(</body><div title='#{alert}'></div></html>))
      end

      it "skips one in a double-quoted attribute value after the real one" do
        html = %(<html><body><p>end</p></body><div title="#{alert}"></div></html>)
        content = inject(html)

        toolbar_before(content, %(</body><div title="))
        expect(content).to end_with(%(</body><div title="#{alert}"></div></html>))
      end

      it "leaves alone a page whose only </body> is in an attribute value" do
        html = %(<html><body><div data-props='{"html":"#{alert}"}'></div></html>)

        expect(inject(html)).to eq(html)
      end

      it "skips quotes that do not follow an equals sign, as the browser does" do
        content = inject(%(<html><body><div a"b c='x'>"</div><p>end</p></body></html>))

        expect(toolbar_before(content, "</body></html>")).to be > content.index("<p>end</p>")
      end

      it "leaves the page alone when a tag or a quoted value is never closed" do
        [
          %(<html><body><p>end</p></body><div title="#{alert}),
          %(<html><body><p>end</p><div title="x></body></html>),
          %(<html><body><p>end</p></body><div title=x)
        ].each { |html| expect(inject(html)).to eq(html) }
      end

      %w[xmp iframe noembed noframes noscript].each do |name|
        it "skips one in a <#{name}> element" do
          html = %(<html><body><p>end</p></body><#{name}>#{alert}</#{name}></html>)
          content = inject(html)

          toolbar_before(content, "</body><#{name}>")
          expect(content).to end_with(%(</body><#{name}>#{alert}</#{name}></html>))
        end
      end

      it "leaves the page alone after a <plaintext>, which never closes" do
        html = %(<html><body><plaintext></body></html>)

        expect(inject(html)).to eq(html)
      end

      # In a script, <!-- followed by <script enters a state where </script> does not close
      # it: rather than follow it, the page is left without a toolbar.
      it "leaves the page alone after a double-escaped script" do
        html = %(<html><body><script><!--<script></script>"#{alert}"--></script><p>end</p></body></html>)

        expect(inject(html)).to eq(html)
      end

      it "still injects after a script holding a plain <!-- comment" do
        content = inject(%(<html><body><script><!-- var a = 1; //--></script><p>end</p></body></html>))

        expect(toolbar_before(content, "</body></html>")).to be > content.index("<p>end</p>")
      end

      # The browser reads attributes as its tokenizer does: an = where an attribute name
      # starts is part of the name, and only tab, line feed, form feed, carriage return and
      # space separate them (not a vertical tab).
      [
        %(<p ="><script>">),
        %(<p a="1"="><script>">),
        %(<p/="><script>">),
        %(<p a=\v"><script>">)
      ].each do |tag|
        it "sees the script opened by #{tag.inspect} after the real </body>" do
          tail = %(</body>#{tag}var a = "#{alert}";</script></html>)
          content = inject(%(<html><body><p>end</p>#{tail}))

          toolbar_before(content, tail)
          expect(content).to end_with(tail)
        end
      end

      it "leaves the page alone when its only </body> is in a script opened by <p =\">" do
        html = %(<html><body><p>end</p><p ="><script>">var a = "#{alert}";</script></html>)

        expect(inject(html)).to eq(html)
      end

      it "does not take </body followed by a vertical tab for the closing tag" do
        html = %(<html><body><p>end</p></body\v></html>)

        expect(inject(html)).to eq(html)
      end

      it "scans many scripts in linear time" do
        html = "<html><body>#{"<script>a()</script>" * 40_000}<p>end</p></body></html>"
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        content = inject(html)
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

        toolbar_before(content, "</body></html>")
        expect(elapsed).to be < 1.0
      end

      # Outside <svg> and <math>, <![CDATA[ is a bogus comment that ends at the first >; inside,
      # a CDATA section that ends at ]]>. The scanner does not follow foreign content, so it
      # only goes on when both readings agree.
      it "skips a CDATA section without > before its end" do
        content = inject(%(<html><body><svg><![CDATA[ a < b ]]></svg><p>end</p></body></html>))

        expect(toolbar_before(content, "</body></html>")).to be > content.index("<p>end</p>")
      end

      it "leaves the page alone rather than inject into a CDATA section holding a >" do
        html = %(<html><body><p>end</p></body><svg><![CDATA[ a > b </body> ]]></svg></html>)

        expect(inject(html)).to eq(html)
      end
    end

    # The token and the nonce come from the gem and from Rails today; the injector escapes
    # them anyway, as it writes into the application's own page.
    context "with a token or a nonce carrying markup" do
      let(:hostile) { %q{x'"></div></script><script>alert(1)</script>} }
      let(:html) { "<html><body>hi</body></html>" }

      before { Profiler.configure { |c| c.track_ajax = true } }

      it "keeps the token inside its JavaScript string and its attribute" do
        content = described_class.new([html], hostile).inject.join

        expect(content).not_to include("<script>alert(1)")
        expect(content).not_to include("></div></script>")
        assignment = content[/window\.__PROFILER_PARENT_TOKEN__ = (.*);$/, 1]
        expect(JSON.parse(assignment)).to eq(hostile)
        expect(content).to include(%q{data-token="x&#39;&quot;&gt;&lt;/div&gt;&lt;/script&gt;})
      end

      it "keeps the nonce inside its attribute" do
        content = described_class.new([html], token, hostile).inject.join

        expect(content).not_to include("<script>alert(1)")
        expect(content).to include(%q{nonce="x&#39;&quot;&gt;})
      end
    end
  end

  # The interceptor and the CSS are the same for every request: read and built once, not
  # per request.
  describe "memoization" do
    let(:html) { "<html><body>hi</body></html>" }

    before do
      Profiler.configure { |c| c.track_ajax = true }
      described_class.instance_variable_set(:@ajax_interceptor_code, nil)
    end

    it "reads the interceptor script once for many injections" do
      expect(File).to receive(:read).with(described_class::INTERCEPTOR_PATH).once.and_call_original

      3.times { described_class.new([html], token).inject }
    end

    it "does not keep a failed read" do
      allow(File).to receive(:read).with(described_class::INTERCEPTOR_PATH).and_raise(Errno::ENOENT)
      allow(Profiler).to receive(:log_error)
      described_class.new([html], token).inject
      allow(File).to receive(:read).with(described_class::INTERCEPTOR_PATH).and_call_original

      expect(described_class.new([html], token).inject.join).to include("__PROFILER")
    end

    it "builds the toolbar CSS once" do
      expect(described_class.toolbar_styles).to equal(described_class.toolbar_styles)
    end

    it "scopes every selector of the toolbar CSS to the toolbar elements, so that it cannot reach the host page" do
      css = described_class.toolbar_styles.gsub(%r{/\*.*?\*/}m, "")
      # Keyframe steps (from, to, 40%) are not selectors of the page.
      blocks = css.gsub(/@keyframes[^{]*\{(?:[^{}]*\{[^{}]*\})*\s*\}/m, "")
      # A media query wraps scoped rules: its own prelude is not a selector.
      blocks = blocks.gsub(/@media[^{]*\{/, "")
      selectors = blocks.scan(/([^{}]+)\{/).flatten.flat_map { |list| list.split(",") }.map(&:strip).reject(&:empty?)
      scoped = /\A(?:#profiler-toolbar(?:-toggle)?|\.profiler-root)(?![\w-])/

      expect(selectors).not_to be_empty
      expect(selectors.reject { |selector| selector.match?(scoped) }).to eq([])
    end

    it "prefixes the keyframes of the toolbar so that they cannot collide with the host page" do
      names = described_class.toolbar_styles.scan(/@keyframes\s+([\w-]+)/).flatten

      expect(names).not_to be_empty
      expect(names).to all(start_with("pf"))
    end

    describe "pins" do
      let(:root) { File.expand_path("../..", __dir__) }
      let(:css) { described_class.toolbar_styles }
      let(:scss_classes) do
        File.read(File.join(root, "app/assets/stylesheets/profiler/_toolbar.scss"))
            .scan(/\.(profiler-pin[\w-]*)/).flatten.uniq
      end
      let(:tsx_classes) do
        files = Dir[File.join(root, "app/assets/typescript/profiler/**/*.tsx")].reject { |f| f.include?(".test.") }
        files.flat_map { |f| File.read(f).scan(/(?<![\w-])(profiler-pin[\w-]*)/).flatten }.uniq
      end

      it "styles every .profiler-pin* class of the dashboard stylesheet" do
        expect(scss_classes).to include("profiler-pinbar", "profiler-pin-remove", "profiler-pin-switch-knob")
        missing = scss_classes.reject { |name| css.match?(/\.#{Regexp.escape(name)}(?![\w-])/) }

        expect(missing).to eq([])
      end

      it "styles every .profiler-pin* class the toolbar components render, except the modifier without a rule" do
        expect(tsx_classes).to include("profiler-pinbar", "profiler-pin-button", "profiler-pin-note")
        missing = tsx_classes.reject { |name| css.match?(/\.#{Regexp.escape(name)}(?![\w-])/) }

        # profiler-pin--env is a hook for tests and styling, with no rule in either stylesheet.
        expect(missing).to eq(["profiler-pin--env"])
      end

      it "builds the pin rules from variables that the light and the dark theme both define" do
        pin_css = css[css.index(".profiler-pinbar").to_i..]
        used = pin_css.scan(/var\((--[\w-]+)\)/).flatten.uniq
        dark = css[/\.profiler-root\s*\{(.*?)\}/m, 1]
        light = css[/\.profiler-root\[data-theme="light"\]\s*\{(.*?)\}/m, 1]
        colors = used - %w[--pf-mono --pf-tf]

        expect(pin_css).to include(".profiler-pin-remove")
        expect(colors).not_to be_empty
        expect(colors.reject { |name| dark.include?("#{name}:") }).to eq([])
        expect(colors.select { |name| name.match?(/text|muted|raised|amber|border/) && !light.include?("#{name}:") }).to eq([])
      end

      it "puts the pin styles in the injected page" do
        html = described_class.new(["<html><body></body></html>"], token).inject.join

        expect(html).to match(%r{<style[^>]*>.*#profiler-toolbar \.profiler-pinbar.*#profiler-toolbar \.profiler-pin-remove.*</style>}m)
      end
    end

    describe "layout of the pin zone" do
      let(:root) { File.expand_path("../..", __dir__) }
      let(:css) { described_class.toolbar_styles.gsub(%r{/\*.*?\*/}m, "") }
      let(:scss) { File.read(File.join(root, "app/assets/stylesheets/profiler/_toolbar.scss")) }

      def injected_rule(selector)
        css[/(?:\A|\})\s*#{Regexp.escape("#profiler-toolbar #{selector}")}\s*\{(.*?)\}/m, 1]
      end

      def scss_rule(selector)
        scss[/^#{Regexp.escape(selector)} \{(.*?)^\}/m, 1]
      end

      it "lets the bar grow in height, so that a row of pins fits under the items" do
        bar = css[/(?:\A|\})\s*#profiler-toolbar\s*\{(.*?)\}/m, 1]

        expect(bar).to match(/min-height:\s*44px/)
        expect(bar).not_to match(/(?<![\w-])height:/)
      end

      it "puts the pin zone on a row of its own under the items at any width, with no script" do
        container = injected_rule(".profiler-toolbar-container")
        main = injected_rule(".profiler-toolbar-main")
        pinbar = injected_rule(".profiler-pinbar")

        expect(container).to match(/flex-wrap:\s*wrap/)
        expect(container).to match(/min-height:\s*43px/)
        expect(main).to match(/flex:\s*none/)
        expect(main).not_to match(/flex-wrap:\s*wrap/)
        expect(pinbar).to match(/flex:\s*0 0 100%/)
        expect(pinbar).not_to match(/flex:\s*1 1/)
        expect(pinbar).to match(/flex-wrap:\s*wrap/)
        expect(pinbar).to match(/min-height:\s*32px/)
        expect(pinbar).to match(/min-width:\s*0/)
        expect(pinbar).not_to match(/overflow/)
      end

      it "keeps the dashboard stylesheet in step with the injected rules" do
        {".profiler-toolbar-container" => ["flex-wrap: wrap", "min-height: 43px"],
         ".profiler-toolbar-main" => ["flex: none"],
         ".profiler-pinbar" => ["flex: 0 0 100%", "flex-wrap: wrap", "min-width: 0", "min-height: 32px"]}.each do |selector, declarations|
          declarations.each do |declaration|
            expect(scss_rule(selector)).to include(declaration), "#{selector} lacks #{declaration} in _toolbar.scss"
            expect(injected_rule(selector)).to include(declaration), "#{selector} lacks #{declaration} in the injected CSS"
          end
        end
      end
    end

    describe "handle and tab" do
      let(:root) { File.expand_path("../..", __dir__) }
      let(:css) { described_class.toolbar_styles.gsub(%r{/\*.*?\*/}m, "") }
      let(:scss) { File.read(File.join(root, "app/assets/stylesheets/profiler/_toolbar.scss")) }
      let(:variables) { File.read(File.join(root, "app/assets/stylesheets/profiler/_variables.scss")) }
      let(:html) { described_class.new(["<html><body></body></html>"], token).inject.join }
      let(:button) { html[/<button id="profiler-toolbar-toggle".*?<\/button>/m] }

      # A selector list is matched whatever white space follows its commas.
      def injected_rule(selector)
        pattern = selector.split(/,\s*/).map { |part| Regexp.escape(part) }.join(",\\s*")
        css[/(?:\A|\})\s*#{pattern}\s*\{(.*?)\}/m, 1]
      end

      it "renders the handle as a real button that names itself, says whether the bar is open and has no text glyph" do
        expect(button).to include('type="button"')
        expect(button).to include('aria-label="Collapse the bar"')
        expect(button).to include('aria-expanded="true"')
        expect(button).to include('aria-keyshortcuts="Alt+P"')
        expect(button).not_to include("title=")
        expect(button).not_to include("&#9654;")
      end

      it "draws the panel icon at 16 x 14 with a 1.5 stroke and the logo as inline SVG, with no external image" do
        icon = button[/<svg class="profiler-toggle-icon".*?<\/svg>/m]

        expect(icon).to include('width="16" height="14"')
        expect(icon).to include('stroke-width="1.5"')
        expect(icon).to include('stroke-linecap="round"')
        expect(icon).to include('aria-hidden="true"')
        expect(button).to match(/<svg class="profiler-toggle-logo"[^>]*viewBox="24 32 80 64"/)
        expect(button).not_to match(/<img|url\(/)
      end

      it "has a status dot and a tooltip with the shortcut for both states, hidden from the accessibility tree" do
        expect(button).to include('<span class="profiler-toggle-dot" aria-hidden="true"></span>')
        tip = button[/<span class="profiler-toggle-tip".*<\/span>\s*<\/button>/m]
        expect(tip).to include('aria-hidden="true"')
        expect(tip).to include("Collapse the bar")
        expect(tip).to include("Open the bar")
        expect(tip).to include("<kbd>Alt+P</kbd>")
      end

      it "tells the collapsed state to assistive technology from the inline script, with no new inline style" do
        script = html[/<script>\(function\(\)\{function g.*?<\/script>/m]

        expect(script).to include("tog.setAttribute('aria-label','Open the bar')")
        expect(script).to include("tog.setAttribute('aria-expanded','false')")
        expect(html.scan(/<[a-z]+[^>]*\sstyle=/)).to eq([])
      end

      it "gives the inline script and style the nonce, and the handle none of its own" do
        nonced = described_class.new(["<html><body></body></html>"], token, "n0nce").inject.join

        expect(nonced).to match(/<script nonce="n0nce">\(function\(\)\{function g/)
        expect(nonced).to include('<style nonce="n0nce">')
        expect(nonced[/<button id="profiler-toolbar-toggle".*?<\/button>/m]).not_to include("nonce")
      end

      it "makes the handle the right edge of the bar: 22px wide, as high as the bar, hairline on its left, flat" do
        handle = injected_rule("#profiler-toolbar-toggle")

        expect(handle).to include("width: 22px")
        expect(handle).to include("height: var(--pf-bar-h, 44px)")
        expect(handle).to include("border-left: 1px solid var(--pf-border-s)")
        expect(handle).to include("background: var(--pf-surface)")
        expect(handle).to include("box-shadow: none")
        expect(handle).not_to match(/gradient/)
        toggle_rules = css.scan(/#profiler-toolbar-toggle[^{]*\{([^}]*)\}/).flatten.join
        expect(toggle_rules).not_to match(/gradient|box-shadow:\s*+(?!none)/)
      end

      it "widens the handle to 30px on hover and on keyboard focus, amber on the raised background, with an inner ring" do
        hover = injected_rule("#profiler-toolbar-toggle:hover, #profiler-toolbar-toggle:focus-visible")
        ring = injected_rule("#profiler-toolbar-toggle:focus-visible")

        expect(hover).to include("width: 30px")
        expect(hover).to include("color: var(--pf-amber)")
        expect(hover).to include("background: var(--pf-raised)")
        expect(ring).to include("outline: 2px solid var(--pf-amber)")
        expect(ring).to include("outline-offset: -2px")
        expect(injected_rule("#profiler-toolbar-toggle")).to include("transition: width 160ms")
      end

      it "turns the handle into a 22 x 56 tab with a 6px top left corner when collapsed" do
        tab = injected_rule('#profiler-toolbar-toggle[data-collapsed="true"]')

        expect(tab).to include("height: 56px")
        expect(tab).to include("border-radius: 6px 0 0 0")
        expect(tab).to include("border-top: 1px solid var(--pf-border-s)")
        expect(injected_rule('#profiler-toolbar-toggle[data-collapsed="true"] .profiler-toggle-logo')).to include("display: block")
        expect(injected_rule('#profiler-toolbar-toggle[data-collapsed="true"] .profiler-toggle-icon')).to include("display: none")
      end

      it "shows the dot only on the tab and only once a state is known, in the success, warning and error colors" do
        expect(injected_rule("#profiler-toolbar-toggle .profiler-toggle-dot")).to include("width: 6px", "height: 6px", "display: none")
        expect(injected_rule('#profiler-toolbar-toggle[data-collapsed="true"][data-state] .profiler-toggle-dot')).to include("display: block")
        {"ok" => "success", "warning" => "warning", "error" => "error"}.each do |state, color|
          expect(injected_rule(%(#profiler-toolbar-toggle[data-state="#{state}"] .profiler-toggle-dot))).to include("background: var(--pf-#{color})")
        end
      end

      it "shows the tooltip on focus as well as on hover" do
        expect(css).to match(/#profiler-toolbar-toggle:hover \.profiler-toggle-tip,\s*#profiler-toolbar-toggle:focus-visible \.profiler-toggle-tip\s*\{\s*opacity: 1/)
      end

      it "drops the transitions of the handle and the tip under prefers-reduced-motion" do
        reduced = css[/@media \(prefers-reduced-motion: reduce\)\s*\{\s*#profiler-toolbar-toggle.*?\}\s*\}/m]

        expect(reduced).to include("transition: none")
        expect(reduced).to include(".profiler-toggle-tip")
      end

      it "leaves room for the handle: the bar goes to the edge and its rows keep 22px on the right" do
        bar = css[/(?:\A|\})\s*#profiler-toolbar\s*\{(.*?)\}/m, 1]
        container = injected_rule("#profiler-toolbar .profiler-toolbar-container")

        expect(bar).to match(/right:\s*0;/)
        expect(container).to include("padding-right: 22px")
        expect(container).to include("box-sizing: border-box")
      end

      it "keeps the dashboard stylesheet in step with the handle, the tab and the pin zone" do
        [["#profiler-toolbar-toggle", ["width: 22px", "height: var(--pf-bar-h, 44px)", "box-sizing: border-box"]],
         [".profiler-toolbar-container", ["padding-right: 22px"]],
         [".profiler-pinbar", ["min-height: 32px", "gap: 0", "padding: 0 12px 0 10px"]],
         [".profiler-pin", ["min-height: 31px", "padding: 0 10px"]]].each do |selector, declarations|
          injected = injected_rule(selector.start_with?("#profiler-toolbar-toggle") ? selector : "#profiler-toolbar #{selector}")
          source = scss[/^#{Regexp.escape(selector)} \{(.*?)^\}/m, 1]
          declarations.each do |declaration|
            expect(source).to include(declaration), "#{selector} lacks #{declaration} in _toolbar.scss"
            expect(injected).to include(declaration), "#{selector} lacks #{declaration} in the injected CSS"
          end
        end
        ['&[data-collapsed="true"]', "height: 56px", "border-radius: 6px 0 0 0", "width: 30px", "@media (hover: none)",
         "@media (prefers-reduced-motion: reduce)", ".profiler-pin:focus-within .profiler-pin-remove"].each do |piece|
          expect(scss).to include(piece)
        end
        expect(css).to include("@media (hover: none)")
        expect(css).to include(".profiler-pin:focus-within .profiler-pin-remove")
      end

      it "folds the pin actions away only by style: visible on hover, on focus, without hover, and the refresh always" do
        folded = injected_rule("#profiler-toolbar .profiler-pin-remove, #profiler-toolbar .profiler-pin-reset, #profiler-toolbar .profiler-pin-refresh")
        shown = css[/#profiler-toolbar \.profiler-pin:hover \.profiler-pin-remove,.*?\{(.*?)\}/m, 1]
        touch = css[/@media \(hover: none\)\s*\{(.*?\})\s*\}/m, 1]

        expect(folded).to include("width: 0", "opacity: 0")
        expect(folded).not_to match(/display:\s*none|visibility:\s*hidden/)
        expect(shown).to include("width: 24px", "opacity: 1")
        expect(css).to match(/\.profiler-pin:focus-within \.profiler-pin-reset/)
        expect(css).to match(/\.profiler-pin-refresh\s*\{\s*width: 24px/)
        expect(touch).to include("width: 24px", "opacity: 1")
      end

      it "gives every pin control at least 24px to hit" do
        expect(css).to match(/\.profiler-pin-edit,\s*#profiler-toolbar \.profiler-pin-switch \{[^}]*min-height: 24px/)
        expect(css).to match(/\.profiler-pinbar-add \{[^}]*min-height: 24px/)
        expect(css).to match(/\.profiler-pin-input \{[^}]*min-height: 24px/)
        expect(injected_rule("#profiler-toolbar .profiler-pin-remove, #profiler-toolbar .profiler-pin-reset, #profiler-toolbar .profiler-pin-refresh")).to include("height: 24px")
      end

      describe "contrast" do
        def hex_to_luminance(hex)
          channels = hex.delete("#").scan(/../).map { |c| c.to_i(16) / 255.0 }
          r, g, b = channels.map { |v| v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055)**2.4 }
          (0.2126 * r) + (0.7152 * g) + (0.0722 * b)
        end

        def ratio(foreground, background)
          light, dark = [hex_to_luminance(foreground), hex_to_luminance(background)].sort.reverse
          (light + 0.05) / (dark + 0.05)
        end

        let(:full_css) { described_class.toolbar_styles }
        let(:themes) do
          {"dark" => full_css[/\.profiler-root\s*\{(.*?)\}/m, 1],
           "light" => full_css[/\.profiler-root\[data-theme="light"\]\s*\{(.*?)\}/m, 1]}.transform_values do |block|
            block.scan(/--pf-([\w-]+):\s*(#[0-9a-fA-F]{6})/).to_h
          end
        end

        it "keeps 4.5:1 for the texts of the pin zone, the tooltip and the tab, in both themes" do
          pairs = {"dim" => %w[bg surface raised], "error-fg" => %w[bg], "text" => %w[bg raised], "amber" => %w[bg],
                   "success" => %w[bg], "warning" => %w[bg]}
          themes.each do |theme, colors|
            pairs.each do |foreground, backgrounds|
              backgrounds.each do |background|
                expect(ratio(colors.fetch(foreground), colors.fetch(background))).to be >= 4.5,
                                                                                    "#{theme}: #{foreground} on #{background}"
              end
            end
          end
        end

        it "keeps 3:1 for the icon, the logo and the dot against what they sit on, in both themes" do
          themes.each do |theme, colors|
            %w[surface raised].each do |background|
              %w[dim amber].each do |foreground|
                expect(ratio(colors.fetch(foreground), colors.fetch(background))).to be >= 3, "#{theme}: #{foreground} on #{background}"
              end
            end
            %w[success warning error].each do |dot|
              expect(ratio(colors.fetch(dot), colors.fetch("surface"))).to be >= 3, "#{theme}: #{dot} dot"
            end
          end
        end

        it "gives the dashboard stylesheet the same two new text colors as the injected one" do
          dashboard = variables.scan(/--profiler-(text-dim|error-fg):\s*(#[0-9a-fA-F]{6})/)

          expect(dashboard.map(&:last)).to eq([themes["dark"]["dim"], themes["dark"]["error-fg"],
                                               themes["light"]["dim"], themes["light"]["error-fg"],
                                               themes["light"]["dim"], themes["light"]["error-fg"]])
        end
      end
    end
  end
end
