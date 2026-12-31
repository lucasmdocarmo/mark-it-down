import AppKit
import WebKit

extension SelfTestSuite {
    /// The page starts from the bundle, and the content policy holds.
    static let boot = SelfTestSuite(name: "boot") { context in
        let view = EditorWebView()
        let bridge = EditorBridge(webView: view)
        let window = makeWindow(showing: view)
        window.orderFrontRegardless()
        defer { window.close() }

        let deadline = ContinuousClock.now + .seconds(10)
        while !bridge.isReady, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        context.check("page posts ready", bridge.isReady)
        guard bridge.isReady else { return }

        @MainActor func page(_ script: String) async throws -> String {
            let value = try await view.callAsyncJavaScript(script, contentWorld: .page)
            return value as? String ?? String(describing: value)
        }

        let inline = try await page("""
            const script = document.createElement('script');
            script.textContent = 'window.inlineRan = true';
            document.head.append(script);
            return window.inlineRan ? 'ran' : 'blocked';
            """)
        context.check("inline script did not run", inline == "blocked", inline)

        let eval = try await page("try { new Function('return 1')(); return 'ran' } catch (error) { return error.name }")
        context.check("new Function throws", eval == "EvalError", eval)

        let wasm = try await page("""
            try {
              await WebAssembly.compile(new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0]));
              return 'compiled';
            } catch (error) { return String(error) }
            """)
        context.check("WebAssembly.compile works", wasm == "compiled", wasm)

        // The notices and Info.plist sit above the web files. Encoded slashes get the dots past WebKit's own
        // tidying, and the extra depth covers a join that leaves a doubled slash. The page is the control.
        let statuses = try await page("""
            const paths = ['index.html', '../../Info.plist', '..%2FNOTICES.txt',
              '..%2F..%2F..%2FInfo.plist', '%2e%2e%2f%2e%2e%2f%2e%2e%2fInfo.plist'];
            const results = await Promise.all(paths.map(path => fetch('mid-app://app/' + path)));
            return results.map(result => result.status).join(' ');
            """)
        context.check("../ in a mid-app path returns 404", statuses == "200 404 404 404 404", statuses)

        // Addresses of the app itself: if the guard fails here, nothing reaches another app.
        let stayed = try await page("""
            window.stillHere = 'stayed';
            const link = document.createElement('a');
            link.href = 'mid-app://app/evil.html';
            document.body.append(link);
            link.click();
            link.target = '_blank';
            link.click();
            location.href = 'mid-app://app/';
            await new Promise(resolve => setTimeout(resolve, 300));
            link.remove();
            return location.href + ' ' + window.stillHere;
            """)
        context.check("the page can't be left", stayed == "mid-app://app/index.html stayed", stayed)
    }
}
