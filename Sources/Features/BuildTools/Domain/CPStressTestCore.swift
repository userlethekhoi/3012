import Foundation

public enum CPLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case cpp
    case c
    case python

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cpp: return "C++20"
        case .c: return "C17"
        case .python: return "Python 3"
        }
    }

    public var fileExtension: String {
        switch self {
        case .cpp: return "cpp"
        case .c: return "c"
        case .python: return "py"
        }
    }
}

public struct CPStressTestCaseMismatch: Codable, Equatable, Sendable {
    public let iteration: Int
    public let input: String
    public let expectedOutput: String
    public let actualOutput: String

    public init(
        iteration: Int,
        input: String,
        expectedOutput: String,
        actualOutput: String
    ) {
        self.iteration = iteration
        self.input = input
        self.expectedOutput = expectedOutput
        self.actualOutput = actualOutput
    }
}

public struct CPStressTestReport: Codable, Equatable, Sendable {
    public let passedIterations: Int
    public let requestedIterations: Int
    public let mismatch: CPStressTestCaseMismatch?
    public let compilerError: String?

    public var allPassed: Bool {
        mismatch == nil && compilerError == nil && requestedIterations > 0 && passedIterations >= requestedIterations
    }

    public init(
        passedIterations: Int,
        requestedIterations: Int,
        mismatch: CPStressTestCaseMismatch? = nil,
        compilerError: String? = nil
    ) {
        self.passedIterations = passedIterations
        self.requestedIterations = requestedIterations
        self.mismatch = mismatch
        self.compilerError = compilerError
    }
}

public enum CPStressTestCore {
    public static func buildStressTestCommand(
        language: CPLanguage,
        fastRelativePath: String,
        bruteRelativePath: String,
        generatorRelativePath: String,
        iterations: Int
    ) -> String? {
        guard let safeFast = debugCoreValidatedRelativePath(fastRelativePath),
              let safeBrute = debugCoreValidatedRelativePath(bruteRelativePath),
              let safeGen = debugCoreValidatedRelativePath(generatorRelativePath) else {
            return nil
        }

        let count = max(1, min(iterations, 500))
        let qDotFast = debugCoreShellSingleQuote("./" + safeFast)
        let qDotBrute = debugCoreShellSingleQuote("./" + safeBrute)
        let qDotGen = debugCoreShellSingleQuote("./" + safeGen)

        let compileAndExecStep: String
        let runGen: String
        let runBrute: String
        let runFast: String

        switch language {
        case .cpp:
            compileAndExecStep = """
            if ! g++ -std=c++20 -O2 -o "$T/fast" \(qDotFast) 2>"$T/cerr.txt" || ! g++ -std=c++20 -O2 -o "$T/brute" \(qDotBrute) 2>>"$T/cerr.txt" || ! g++ -std=c++20 -O2 -o "$T/gen" \(qDotGen) 2>>"$T/cerr.txt"; then
              printf '===3012_CP_COMPILE_ERR===\\n'
              cat "$T/cerr.txt"
              printf '\\n===3012_CP_END===\\n'
              exit 1
            fi
            """
            runGen = "run_t \"$T/gen\" \"$i\" < /dev/null > \"$T/in.txt\" 2>\"$T/gerr.txt\""
            runBrute = "run_t \"$T/brute\" < \"$T/in.txt\" > \"$T/exp.txt\" 2>&1"
            runFast = "run_t \"$T/fast\" < \"$T/in.txt\" > \"$T/act.txt\" 2>&1"

        case .c:
            compileAndExecStep = """
            if ! gcc -std=c17 -O2 -o "$T/fast" \(qDotFast) -lm 2>"$T/cerr.txt" || ! gcc -std=c17 -O2 -o "$T/brute" \(qDotBrute) -lm 2>>"$T/cerr.txt" || ! gcc -std=c17 -O2 -o "$T/gen" \(qDotGen) -lm 2>>"$T/cerr.txt"; then
              printf '===3012_CP_COMPILE_ERR===\\n'
              cat "$T/cerr.txt"
              printf '\\n===3012_CP_END===\\n'
              exit 1
            fi
            """
            runGen = "run_t \"$T/gen\" \"$i\" < /dev/null > \"$T/in.txt\" 2>\"$T/gerr.txt\""
            runBrute = "run_t \"$T/brute\" < \"$T/in.txt\" > \"$T/exp.txt\" 2>&1"
            runFast = "run_t \"$T/fast\" < \"$T/in.txt\" > \"$T/act.txt\" 2>&1"

        case .python:
            compileAndExecStep = """
            if ! PYTHONPYCACHEPREFIX="$T/pycache" python3 -m py_compile \(qDotFast) \(qDotBrute) \(qDotGen) 2>"$T/cerr.txt"; then
              printf '===3012_CP_COMPILE_ERR===\\n'
              cat "$T/cerr.txt"
              printf '\\n===3012_CP_END===\\n'
              exit 1
            fi
            """
            runGen = "run_t python3 \(qDotGen) \"$i\" < /dev/null > \"$T/in.txt\" 2>\"$T/gerr.txt\""
            runBrute = "run_t python3 \(qDotBrute) < \"$T/in.txt\" > \"$T/exp.txt\" 2>&1"
            runFast = "run_t python3 \(qDotFast) < \"$T/in.txt\" > \"$T/act.txt\" 2>&1"
        }

        return """
        umask 077
        T=$(mktemp -d /tmp/3012-cp.XXXXXX) || exit 1
        trap 'rm -rf "$T"' EXIT INT TERM
        run_t() { if command -v timeout >/dev/null 2>&1; then timeout 5s "$@"; else "$@"; fi; }
        \(compileAndExecStep)
        i=1
        while [ "$i" -le \(count) ]; do
          if ! \(runGen); then
            printf '===3012_CP_COMPILE_ERR===\\n'
            printf 'Generator failed on iteration %d\\n' "$i"
            cat "$T/gerr.txt" 2>/dev/null || true
            printf '\\n===3012_CP_END===\\n'
            exit 1
          fi
          \(runBrute); brc=$?
          if [ "$brc" -eq 124 ]; then
            printf '\\n[Brute TLE after 5s]\\n' >> "$T/exp.txt"
          elif [ "$brc" -ne 0 ]; then
            printf '\\n[Brute exited with code %d]\\n' "$brc" >> "$T/exp.txt"
          fi
          \(runFast); frc=$?
          if [ "$frc" -eq 124 ]; then
            printf '\\n[Fast TLE after 5s]\\n' >> "$T/act.txt"
          elif [ "$frc" -ne 0 ]; then
            printf '\\n[Fast exited with code %d]\\n' "$frc" >> "$T/act.txt"
          fi
          if [ "$brc" -ne "$frc" ] || ! diff -u -w -B "$T/exp.txt" "$T/act.txt" >/dev/null 2>&1; then
            printf '===3012_CP_MISMATCH_ITER:%d===\\n' "$i"
            printf '===3012_CP_INPUT===\\n'
            head -c 16384 "$T/in.txt"
            printf '\\n===3012_CP_EXPECTED===\\n'
            head -c 16384 "$T/exp.txt"
            printf '\\n===3012_CP_ACTUAL===\\n'
            head -c 16384 "$T/act.txt"
            printf '\\n===3012_CP_END===\\n'
            exit 1
          fi
          i=$((i + 1))
        done
        printf '===3012_CP_PASS:%d===\\n' \(count)
        """
    }

    public static func parseStressTestOutput(
        _ output: String,
        requestedIterations: Int
    ) -> CPStressTestReport {
        let normalized = debugCoreStripANSI(output).replacingOccurrences(of: "\r\n", with: "\n")
        let req = max(0, requestedIterations)
        let lines = normalized.components(separatedBy: "\n")

        for idx in 0..<lines.count {
            let line = lines[idx]

            if line == "===3012_CP_COMPILE_ERR===" {
                var bodyLines: [String] = []
                var cursor = idx + 1
                while cursor < lines.count {
                    if lines[cursor] == "===3012_CP_END===" {
                        break
                    }
                    bodyLines.append(lines[cursor])
                    cursor += 1
                }
                let errText = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                return CPStressTestReport(
                    passedIterations: 0,
                    requestedIterations: req,
                    mismatch: nil,
                    compilerError: errText.isEmpty ? "Compilation failed." : errText
                )
            }

            if let iter = parseExactDelimitedIntLine(line, prefix: "===3012_CP_MISMATCH_ITER:", suffix: "===") {
                let clampedIter = max(1, iter)
                var cursor = idx + 1
                while cursor < lines.count && lines[cursor] != "===3012_CP_INPUT===" {
                    cursor += 1
                }
                if cursor < lines.count && lines[cursor] == "===3012_CP_INPUT===" {
                    cursor += 1
                }
                let (inputLines, afterInput) = collectLinesUntil(lines, from: cursor, marker: "===3012_CP_EXPECTED===")
                let (expectedLines, afterExpected) = collectLinesUntil(lines, from: afterInput, marker: "===3012_CP_ACTUAL===")
                let (actualLines, _) = collectLinesUntil(lines, from: afterExpected, marker: "===3012_CP_END===")

                return CPStressTestReport(
                    passedIterations: max(0, clampedIter - 1),
                    requestedIterations: req,
                    mismatch: CPStressTestCaseMismatch(
                        iteration: clampedIter,
                        input: trimSingleTrailingEmptyLine(inputLines).joined(separator: "\n"),
                        expectedOutput: trimSingleTrailingEmptyLine(expectedLines).joined(separator: "\n"),
                        actualOutput: trimSingleTrailingEmptyLine(actualLines).joined(separator: "\n")
                    ),
                    compilerError: nil
                )
            }

            if let passed = parseExactDelimitedIntLine(line, prefix: "===3012_CP_PASS:", suffix: "===") {
                return CPStressTestReport(
                    passedIterations: max(0, passed),
                    requestedIterations: req,
                    mismatch: nil,
                    compilerError: nil
                )
            }
        }

        let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        return CPStressTestReport(
            passedIterations: 0,
            requestedIterations: req,
            mismatch: nil,
            compilerError: trimmed.isEmpty ? nil : trimmed
        )
    }

    private static func parseExactDelimitedIntLine(_ line: String, prefix: String, suffix: String) -> Int? {
        guard line.hasPrefix(prefix), line.hasSuffix(suffix), line.count > prefix.count + suffix.count else {
            return nil
        }
        let start = line.index(line.startIndex, offsetBy: prefix.count)
        let end = line.index(line.endIndex, offsetBy: -suffix.count)
        let middle = line[start..<end]
        guard !middle.isEmpty, middle.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }) else {
            return nil
        }
        return Int(middle)
    }

    private static func collectLinesUntil(
        _ lines: [String],
        from startIndex: Int,
        marker: String
    ) -> (collected: [String], nextIndex: Int) {
        var collected: [String] = []
        var cursor = startIndex
        while cursor < lines.count {
            if lines[cursor] == marker {
                return (collected, cursor + 1)
            }
            collected.append(lines[cursor])
            cursor += 1
        }
        return (collected, cursor)
    }

    private static func trimSingleTrailingEmptyLine(_ lines: [String]) -> [String] {
        if lines.last == "" && lines.count > 1 {
            return Array(lines.dropLast())
        }
        return lines
    }

    public static func starterGeneratorTemplate(for language: CPLanguage) -> String {
        switch language {
        case .cpp:
            return """
            #include <cstdlib>
            #include <iostream>
            #include <random>

            int main(int argc, char* argv[]) {
                unsigned int seed = (argc > 1) ? static_cast<unsigned int>(std::strtoul(argv[1], nullptr, 10)) : 1u;
                std::mt19937 rng(seed);
                std::uniform_int_distribution<int> nDist(1, 20);
                std::uniform_int_distribution<int> valDist(-50, 50);

                int n = nDist(rng);
                std::cout << n << "\\n";
                for (int i = 0; i < n; ++i) {
                    if (i > 0) std::cout << ' ';
                    std::cout << valDist(rng);
                }
                std::cout << "\\n";
                return 0;
            }
            """
        case .c:
            return """
            #include <stdio.h>
            #include <stdlib.h>

            int main(int argc, char* argv[]) {
                unsigned int seed = (argc > 1) ? (unsigned int)strtoul(argv[1], NULL, 10) : 1u;
                srand(seed);
                int n = (rand() % 20) + 1;
                printf("%d\\n", n);
                for (int i = 0; i < n; ++i) {
                    if (i > 0) putchar(' ');
                    int v = (rand() % 101) - 50;
                    printf("%d", v);
                }
                putchar('\\n');
                return 0;
            }
            """
        case .python:
            return """
            import random
            import sys

            seed = int(sys.argv[1]) if len(sys.argv) > 1 else 1
            rng = random.Random(seed)
            n = rng.randint(1, 20)
            arr = [rng.randint(-50, 50) for _ in range(n)]
            print(n)
            print(" ".join(map(str, arr)))
            """
        }
    }

    public static func starterBruteForceTemplate(for language: CPLanguage) -> String {
        switch language {
        case .cpp:
            return """
            #include <algorithm>
            #include <iostream>
            #include <limits>
            #include <vector>

            // O(N^2) reference brute-force solution (e.g., Maximum Subarray Sum)
            int main() {
                int n = 0;
                if (!(std::cin >> n) || n <= 0) return 0;
                std::vector<long long> a(n);
                for (int i = 0; i < n; ++i) std::cin >> a[i];

                long long best = std::numeric_limits<long long>::min();
                for (int l = 0; l < n; ++l) {
                    long long sum = 0;
                    for (int r = l; r < n; ++r) {
                        sum += a[r];
                        best = std::max(best, sum);
                    }
                }
                std::cout << best << "\\n";
                return 0;
            }
            """
        case .c:
            return """
            #include <limits.h>
            #include <stdio.h>
            #include <stdlib.h>

            // O(N^2) reference brute-force solution (e.g., Maximum Subarray Sum)
            int main(void) {
                int n = 0;
                if (scanf("%d", &n) != 1 || n <= 0) return 0;
                long long* a = (long long*)malloc((size_t)n * sizeof(long long));
                if (!a) return 1;
                for (int i = 0; i < n; ++i) {
                    if (scanf("%lld", &a[i]) != 1) { free(a); return 1; }
                }
                long long best = LLONG_MIN;
                for (int l = 0; l < n; ++l) {
                    long long sum = 0;
                    for (int r = l; r < n; ++r) {
                        sum += a[r];
                        if (sum > best) best = sum;
                    }
                }
                printf("%lld\\n", best);
                free(a);
                return 0;
            }
            """
        case .python:
            return """
            import sys

            # O(N^2) reference brute-force solution (e.g., Maximum Subarray Sum)
            data = list(map(int, sys.stdin.read().split()))
            if data:
                n = data[0]
                arr = data[1 : 1 + n]
                best = None
                for l in range(len(arr)):
                    total = 0
                    for r in range(l, len(arr)):
                        total += arr[r]
                        if best is None or total > best:
                            best = total
                if best is not None:
                    print(best)
            """
        }
    }
}
