//
//  ApolloComposerTranslation.swift
//  Apollo-Reborn
//
//  The two on-device engines behind the composer's Translate button
//  (ApolloComposerTranslate.xm): Apple Intelligence (FoundationModels, iOS 26+)
//  and Apple Translate (Translation, iOS 18+). The online providers live in
//  ApolloTranslation.xm.
//
//  Why not ApolloAppleTranslationCoordinator? That one serves the feed: one
//  shared target language, a download prompt only once a language shows up in
//  two different comments, and a per-session "declined" list. The composer
//  asks for one translation the user just picked, into whatever language they
//  picked, and should offer Apple's download sheet right away when the
//  language isn't on the phone yet. So it gets its own small path, and the
//  feed's sessions are never torn down by a reply.
//

import Foundation
import os
#if canImport(UIKit)
import UIKit
#endif
#if canImport(FoundationModels)
@_weakLinked import FoundationModels
#endif
#if canImport(Translation) && canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
@_weakLinked import Translation
#endif

private let composerTranslateLog = Logger(subsystem: "apollofix", category: "ComposerTranslate")

@objc(ApolloComposerTranslator)
public final class ApolloComposerTranslator: NSObject {

    private static func makeError(_ code: Int, _ message: String) -> NSError {
        NSError(domain: "ApolloComposerTranslator", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }

    // MARK: - Apple Intelligence

    /// ApolloFoundationModels' codes: 0 available, 1 reported off (iOS 27
    /// reports this to sideloaded apps even when the model works), 2 still
    /// downloading, 3 device not eligible, 4 OS too old, 5 unknown.
    @objc public static func modelStatus() -> Int {
        ApolloFoundationModels.shared.availabilityStatus()
    }

    /// Whether the on-device model writes `code` ("pt", "zh"). True when the
    /// OS can't say, so the attempt decides.
    @objc public static func modelWritesLanguage(_ code: String) -> Bool {
        let supported = ApolloFoundationModels.shared.supportedLanguageCodes()
        if supported.isEmpty { return true }
        // The model lists Norwegian as Bokmål.
        return supported.contains(code.lowercased()) || (code.lowercased() == "no" && supported.contains("nb"))
    }

    #if canImport(FoundationModels)
    private static var cachedModel: Any?

    @available(iOS 26.0, *)
    private static func model() -> SystemLanguageModel {
        if let model = cachedModel as? SystemLanguageModel { return model }
        // Translating the user's own text is a content transformation; the
        // default guardrails refuse ordinary Reddit talk far too often (see
        // ApolloFoundationModels.summarizationModel()).
        let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
        cachedModel = model
        return model
    }
    #endif

    /// Translates `text` (already prepared by ApolloComposerTranslationPrepare,
    /// so links and formatting are placeholder words) into `targetName`, an
    /// English language name. `sourceName` may be empty. Main-thread callback.
    /// Error codes match ApolloFoundationModels: 7 refused, 8 too long,
    /// 9 busy, 10 language not supported, 2 model not ready, 4 OS too old.
    @objc public static func modelTranslate(_ text: String,
                                            sourceName: String,
                                            targetName: String,
                                            completion: @escaping (String?, NSError?) -> Void) {
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, *) else {
            completion(nil, makeError(4, "Apple Intelligence needs iOS 26 or later"))
            return
        }
        let from = sourceName.isEmpty ? "" : " from \(sourceName)"
        let instructions = """
        You translate text that a person wrote for a Reddit comment or post\(from) into \(targetName). \
        Keep the meaning, tone, slang, emoji, line breaks and paragraphs. Words like APOLLOTRANSLATIONKEEP0TOKEN \
        are placeholders for links, names and formatting: copy every placeholder exactly once, unchanged, \
        where it belongs in the translated sentence. Reply with the \(targetName) translation only, with \
        no notes, quotes or explanations.
        """
        let prompt = "Translate into \(targetName):\n\"\"\"\n\(text)\n\"\"\""
        Task { @MainActor in
            do {
                let session = LanguageModelSession(model: model(), instructions: instructions)
                // Greedy: a translation shouldn't change from one tap to the
                // next. The cap stops a runaway answer; a translation is
                // rarely more than twice the tokens of its source.
                let options = GenerationOptions(sampling: .greedy,
                                                maximumResponseTokens: max(256, text.utf16.count))
                let started = ContinuousClock.now
                let response = try await session.respond(to: prompt, options: options)
                composerTranslateLog.debug("model translated \(text.count) chars in \(String(describing: ContinuousClock.now - started), privacy: .public)")
                completion(response.content, nil)
            } catch {
                completion(nil, classify(error))
            }
        }
        #else
        completion(nil, makeError(4, "Apple Intelligence isn't in this build"))
        #endif
    }

    private static func classify(_ error: Error) -> NSError {
        var code = 5
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), let e = error as? LanguageModelSession.GenerationError {
            switch e {
            case .guardrailViolation, .refusal:     code = 7
            case .exceededContextWindowSize:        code = 8
            case .rateLimited, .concurrentRequests: code = 9
            case .unsupportedLanguageOrLocale:      code = 10
            case .assetsUnavailable:                code = 2
            default:                                code = 5
            }
        }
        #endif
        if error is CancellationError { code = 6 }
        return NSError(domain: "ApolloFoundationModels", code: code,
                       userInfo: [NSLocalizedDescriptionKey: (error as NSError).localizedDescription])
    }

    // MARK: - Apple Translate

    @objc public static func appleTranslateSupported() -> Bool {
        if #available(iOS 18.0, *) { return true }
        return false
    }

    /// 2 = the pair is on the phone, 1 = Apple can download it, 0 = Apple
    /// doesn't translate it. Main-thread callback. The simulator has no
    /// Translation engine, so its build answers 2 and translates through the
    /// Mac (scripts/apple-bridge.sh).
    @objc public static func appleStatus(from source: String, to target: String,
                                         completion: @escaping (Int) -> Void) {
        #if APOLLO_SIM_BUILD
        completion(2)
        #elseif canImport(Translation) && canImport(SwiftUI) && canImport(UIKit)
        guard #available(iOS 18.0, *) else { completion(0); return }
        Task { @MainActor in
            let status = await LanguageAvailability().status(from: Locale.Language(identifier: source),
                                                             to: Locale.Language(identifier: target))
            switch status {
            case .installed: completion(2)
            case .supported: completion(1)
            default:         completion(0)
            }
        }
        #else
        completion(0)
        #endif
    }

    /// Translates `text` from `source` into `target` ("en", "pt"). A pair
    /// already on the phone translates headless on iOS 26; anything else runs
    /// in an invisible SwiftUI host on `host`, which is what lets Apple show
    /// its one-time download sheet over the composer. Main-thread callback.
    @objc public static func appleTranslate(_ text: String, from source: String, to target: String,
                                            host: UIViewController?,
                                            completion: @escaping (String?, NSError?) -> Void) {
        #if APOLLO_SIM_BUILD
        guard #available(iOS 18.0, *) else { completion(nil, makeError(20, "Apple Translate needs iOS 18")); return }
        Task { @MainActor in
            do {
                completion(try await ApolloAppleTranslationCoordinator.hostBridgeTranslate(text: text, source: source, target: target), nil)
            } catch {
                completion(nil, makeError(21, "Apple sim bridge: \(error.localizedDescription). Run scripts/apple-bridge.sh on the Mac."))
            }
        }
        #elseif canImport(Translation) && canImport(SwiftUI) && canImport(UIKit)
        guard #available(iOS 18.0, *) else { completion(nil, makeError(20, "Apple Translate needs iOS 18")); return }
        let from = Locale.Language(identifier: source)
        let to = Locale.Language(identifier: target)
        Task { @MainActor in
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                let status = await LanguageAvailability().status(from: from, to: to)
                if status == .installed {
                    do {
                        let session = TranslationSession(installedSource: from, target: to)
                        completion(try await session.translate(text).targetText, nil)
                    } catch {
                        completion(nil, error as NSError)
                    }
                    return
                }
            }
            #endif
            guard let host, host.view.window != nil else {
                completion(nil, makeError(22, "The composer closed before Apple Translate could start"))
                return
            }
            ApolloComposerTranslationHost.run(text: text, configuration: .init(source: from, target: to),
                                              in: host, completion: completion)
        }
        #else
        completion(nil, makeError(20, "Apple Translate isn't in this build"))
        #endif
    }
}

#if canImport(Translation) && canImport(SwiftUI) && canImport(UIKit)

/// One translation through a `.translationTask`-vended session: a 1x1,
/// invisible hosting controller added to the composer, removed when the
/// translation ends. Apple presents its download sheet from it when the
/// language isn't on the phone yet; dismissing that sheet fails the call.
@available(iOS 18.0, macCatalyst 26.0, *)
@MainActor
private enum ApolloComposerTranslationHost {
    static func run(text: String, configuration: TranslationSession.Configuration, in parent: UIViewController,
                    completion: @escaping (String?, NSError?) -> Void) {
        var hosting: UIHostingController<ApolloComposerTranslationTaskView>?
        var finished = false
        let finish: (String?, NSError?) -> Void = { translated, error in
            guard !finished else { return }
            finished = true
            if let hosting {
                hosting.willMove(toParent: nil)
                hosting.view.removeFromSuperview()
                hosting.removeFromParent()
            }
            hosting = nil
            completion(translated, error)
        }
        let view = ApolloComposerTranslationTaskView(configuration: configuration) { session in
            do {
                let response = try await session.translate(text)
                finish(response.targetText, nil)
            } catch {
                composerTranslateLog.log("hosted Apple translate failed: \((error as NSError).domain, privacy: .public)#\((error as NSError).code)")
                finish(nil, error as NSError)
            }
        }
        let controller = UIHostingController(rootView: view)
        controller.view.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        controller.view.alpha = 0.001
        controller.view.isUserInteractionEnabled = false
        controller.view.backgroundColor = .clear
        parent.addChild(controller)
        parent.view.addSubview(controller.view)
        controller.didMove(toParent: parent)
        hosting = controller
    }
}

@available(iOS 18.0, macCatalyst 26.0, *)
private struct ApolloComposerTranslationTaskView: View {
    let configuration: TranslationSession.Configuration
    let action: (TranslationSession) async -> Void

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .translationTask(configuration) { session in
                await action(session)
            }
    }
}

#endif
