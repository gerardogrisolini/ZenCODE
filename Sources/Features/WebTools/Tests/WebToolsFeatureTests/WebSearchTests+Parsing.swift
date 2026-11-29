//
//  WebSearchTests+Parsing.swift
//  ZenCODE
//
//  Search fixtures trimmed from live DuckDuckGo responses, plus the header
//  and retry, next-form, lite-parsing and bot-check test suites of the
//  web.search tool.
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import WebToolsFeature
import Testing

// MARK: - Fixtures (trimmed from live DuckDuckGo responses)

enum SearchFixtures {
    /// HTML endpoint, first page: a header form (no Next button) and the
    /// Next form with hidden inputs in the engine's own attribute order.
    static let htmlFirstPage = """
    <form name="x" class="header__form" action="/html/" method="post">
      <input name="q" autocomplete="off" class="search__input" type="text" value="swift testing framework" />
      <input name="b" id="search_button_homepage" class="search__button" value="" title="Search" type="submit" />
    </form>
    <div class="result results_links results_links_deep web-result ">
      <h2 class="result__title">
        <a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fdeveloper.apple.com%2Fdocumentation%2Ftesting%2F&amp;rut=e3f3">Swift Testing | Apple Developer Documentation</a>
      </h2>
      <a class="result__url" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fdeveloper.apple.com%2Fdocumentation%2Ftesting%2F&amp;rut=e3f3">developer.apple.com/documentation/testing/</a>
      <a class="result__snippet" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fdeveloper.apple.com%2Fdocumentation%2Ftesting%2F&amp;rut=e3f3">With <b>Swift</b> <b>Testing</b> you leverage powerful and expressive capabilities, and ...</a>
    </div>
    <div class="nav-link">
      <form action="/html/" method="post">
        <input type="submit" class='btn btn--alt' value="Next" />
        <input type="hidden" name="q" value="swift testing framework" />
        <input type="hidden" name="s" value="10" />
        <input type="hidden" name="nextParams" value="" />
        <input type="hidden" name="v" value="l" />
        <input type="hidden" name="o" value="json" />
        <input type="hidden" name="dc" value="11" />
        <input type="hidden" name="api" value="d.js" />
        <input type="hidden" name="vqd" value="4-79106108642940171165729162763734084234" />
          <input name="kl" value="wt-wt" type="hidden" />
      </form>
    </div>
    """

    /// HTML endpoint after a POST: a Previous form (s=0) and a Next form (s=25).
    static let htmlSecondPageForms = """
    <div class="nav-link">
      <form action="/html/" method="post">
        <input type="submit" class='btn btn--alt' value="Previous" />
        <input type="hidden" name="q" value="swift testing framework" />
        <input type="hidden" name="s" value="0" />
        <input type="hidden" name="vqd" value="4-79106108642940171165729162763734084234" />
      </form>
    </div>
    <div class="nav-link">
      <form action="/html/" method="post">
        <input type="submit" class='btn btn--alt' value="Next" />
        <input type="hidden" name="q" value="swift testing framework" />
        <input type="hidden" name="s" value="25" />
        <input type="hidden" name="vqd" value="4-79106108642940171165729162763734084234" />
      </form>
    </div>
    """

    /// Last HTML page: only a Previous form, so there is nothing more to load.
    static let htmlLastPageForms = """
    <div class="nav-link">
      <form action="/html/" method="post">
        <input type="submit" class='btn btn--alt' value="Previous" />
        <input type="hidden" name="q" value="swift testing framework" />
        <input type="hidden" name="s" value="25" />
      </form>
    </div>
    """

    /// Lite endpoint: single-quoted `class`, `href` before `class`, snippet in
    /// a following `<td class='result-snippet'>`, the Next form (repeated at
    /// the bottom of the page) labelled "Next Page &gt;".
    static let liteFirstPage = #"""
    <form class="next_form" action="/lite/" method="post">
        <input type="submit" class='navbutton' value="Next Page &gt;">
        <input type="hidden" name="q" value="swift testing &amp; more">
        <input type="hidden" name="s" value="10">
        <input type="hidden" name="nextParams" value="">
        <input type="hidden" name="v" value="l">
        <input type="hidden" name="o" value="json">
        <input type="hidden" name="dc" value="11">
        <input type="hidden" name="api" value="d.js">
        <input type="hidden" name="vqd" value="4-79106108642940171165729162763734084234">
        &nbsp;&nbsp;&nbsp;&nbsp;
          <input name="kl" value="wt-wt" type="hidden">
    </form>
    <table>
      <tr><td valign="top">1.&nbsp;</td>
        <td>
          <a rel="nofollow" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fdeveloper.apple.com%2Fdocumentation%2Ftesting%2F&amp;rut=e3f3" class='result-link'>Swift Testing | Apple Developer Documentation</a>
        </td>
      </tr>
      <tr>
        <td>&nbsp;&nbsp;&nbsp;</td>
        <td class='result-snippet'>
          With <b>Swift</b> <b>Testing</b> you leverage powerful and expressive
          capabilities of the <b>Swift</b> programming language &amp; more, and ...
        </td>
      </tr>
      <tr><td>&nbsp;</td><td><span class='link-text'>developer.apple.com/documentation/testing/</span></td></tr>
      <tr><td valign="top">2.&nbsp;</td>
        <td><a rel="nofollow" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.swift.org%2Fpackages%2Ftesting.html&amp;rut=21f5" class='result-link'>Testing - Swift.org</a></td>
      </tr>
      <tr><td valign="top">3.&nbsp;</td>
        <td><a rel="nofollow" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fgithub.com%2Fswiftlang%2Fswift%2Dtesting&amp;rut=070e" class='result-link'>Swift Testing - GitHub</a></td>
      </tr>
      <tr>
        <td>&nbsp;&nbsp;&nbsp;</td>
        <td class='result-snippet'>A Swift package for testing.</td>
      </tr>
    </table>
    <form class="next_form" action="/lite/" method="post">
        <input type="submit" class='navbutton' value="Next Page &gt;">
        <input type="hidden" name="q" value="swift testing &amp; more">
        <input type="hidden" name="s" value="10">
        <input type="hidden" name="vqd" value="4-79106108642940171165729162763734084234">
    </form>
    """#

    /// The bot-check page DuckDuckGo serves with HTTP 202.
    static let anomalyPage = """
    <form id="challenge-form" action="//duckduckgo.com/anomaly.js?sv=html&cc=botnet" method="POST">
      <div class="anomaly-modal__mask">
        <div class="anomaly-modal__modal  is-ie" data-testid="anomaly-modal">
          <div class="anomaly-modal__title">Unfortunately, bots use DuckDuckGo too.</div>
          <div class="anomaly-modal__description">Please complete the following challenge to confirm this search was made by a human.</div>
        </div>
      </div>
    </form>
    """

    /// A synthetic HTML-endpoint page with the given result URLs and an
    /// optional Next form (`s` = `nextOffset`).
    static func htmlPage(_ urls: [String], nextOffset: Int? = nil) -> String {
        let results = urls.map { url -> String in
            let encoded = url.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? url
            return """
            <a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=\(encoded)&amp;rut=x">Title of \(url)</a>
            <a class="result__snippet" href="//duckduckgo.com/l/?uddg=\(encoded)&amp;rut=x">Snippet of <b>\(url)</b></a>
            """
        }.joined(separator: "\n")
        guard let nextOffset else { return results }
        return results + """

        <form action="/html/" method="post">
          <input type="submit" class='btn btn--alt' value="Next" />
          <input type="hidden" name="q" value="swift" />
          <input type="hidden" name="s" value="\(nextOffset)" />
          <input type="hidden" name="vqd" value="4-123" />
          <input name="kl" value="wt-wt" type="hidden" />
        </form>
        """
    }

    static func litePage(_ urls: [String], nextOffset: Int? = nil) -> String {
        let results = urls.map { url -> String in
            let encoded = url.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? url
            return """
            <tr><td><a rel="nofollow" href="//duckduckgo.com/l/?uddg=\(encoded)&amp;rut=x" class='result-link'>Lite title of \(url)</a></td></tr>
            <tr><td class='result-snippet'>Lite snippet of \(url)</td></tr>
            """
        }.joined(separator: "\n")
        guard let nextOffset else { return results }
        return results + """

        <form class="next_form" action="/lite/" method="post">
          <input type="submit" class='navbutton' value="Next Page &gt;">
          <input type="hidden" name="q" value="swift">
          <input type="hidden" name="s" value="\(nextOffset)">
          <input type="hidden" name="vqd" value="4-123">
        </form>
        """
    }
}

func pairs(_ fields: [(name: String, value: String)]?) -> [String]? {
    fields?.map { "\($0.name)=\($0.value)" }
}

// MARK: - Headers and retry

@Suite
struct WebSearchHeadersAndRetryTests {



}

// MARK: - Parsing

@Suite
struct WebSearchNextFormTests {






}

@Suite
struct WebSearchLiteParsingTests {







}

// MARK: - Bot check

@Suite
struct WebSearchBotCheckTests {


}
