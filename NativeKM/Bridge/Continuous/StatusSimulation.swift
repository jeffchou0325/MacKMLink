private enum StatusCase: CaseIterable {
    case steady, firstBlocked, secondBlocked, queuedError, completedError
    case gapHealthy, gapStalled, slow, overdue, lateDeadline, layout, vendor
}

func statusTests() throws {
    let stalled = Int32(bitPattern: 0xe000404f)
    let missing = Int32(bitPattern: 0xe00002c0)
    for scenario in StatusCase.allCases {
        let data: DataScenario
        switch scenario {
        case .gapHealthy, .gapStalled: data = .repeatStall
        case .layout: data = .badPipe
        case .vendor: data = .vendorRestart
        default: data = .mixed
        }
        let link = DataMock(data)
        var lines = [String]()
        var calls = 0
        let query: () -> Int32 = {
            calls += 1
            let clock = link.mock
            switch (scenario, calls) {
            case (.firstBlocked, 1), (.secondBlocked, 4), (.gapStalled, 6): return stalled
            case (.queuedError, 5), (.completedError, 6): return missing
            case (.slow, 4): clock.ms += 140
            case (.overdue, 4): clock.ms += 2100
            case (.lateDeadline, 79): clock.ms += 450
            default: break
            }
            return 0
        }
        do {
            let stats = try monitor(link, dataRead: true, outStatus: query, report: { lines.append($0) })
            precondition(stats.elapsed >= 30000 && stats.dataReads == 2)
            switch scenario {
            case .steady:
                precondition(stats.sent == 75 && calls == 79)
                let phases = lines.filter { $0.contains(" GetPipeStatus ") }.prefix(6)
                for (line, expected) in zip(phases, ["before","queued","completed","before","queued","completed"]) {
                    precondition(line.contains("phase=" + expected + " "))
                }
                precondition(lines.contains("pipe=3 #2 submit=400 queued=400"))
                precondition(lines.contains("pipe=3 #2 callback=420 observed=420 status=0 bytes=63"))
            case .slow:
                precondition(lines.contains("maxGetPipeStatusMs=140"))
                precondition(link.mock.writes.prefix(3).elementsEqual([0,540,940]))
            case .lateDeadline:
                precondition(stats.sent == 74 && calls == 79)
            default: fatalError("unexpected success")
            }
        } catch let error as TrialError {
            switch scenario {
            case .layout: precondition(error == .unexpectedLayout && calls == 0)
            case .vendor: precondition(error == .vendorActive && link.mock.ms == 3000)
            case .firstBlocked, .secondBlocked:
                precondition(error == .usb("pipe 3 before", stalled))
                precondition(link.mock.writes.count == (scenario == .firstBlocked ? 0 : 1))
                precondition(lines.contains { $0.contains("rc=0xE000404F") })
            case .queuedError:
                precondition(error == .usb("pipe 3 queued", missing) && link.mock.cancelled.contains(3))
            case .completedError:
                precondition(error == .usb("pipe 3 completed", missing) && !link.mock.cancelled.contains(3))
            default: throw error
            }
        } catch MonitorFailure.receiveGap {
            switch scenario {
            case .gapHealthy, .gapStalled:
                let code = scenario == .gapHealthy ? "0x00000000" : "0xE000404F"
                precondition(lines.contains("pipe=3 #2 GetPipeStatus phase=gap at=2013 duration=0 rc=" + code))
                precondition(lines.contains("pipe=3 #2 pendingSince=400 at=2013 cancelRequested"))
                precondition(link.order == [4,3,2,4,3])
                print(lines.filter { $0.contains("pipe=3 #2") }.joined(separator: "\n"))
            case .overdue:
                precondition(link.mock.writes == [0] && lines.contains("maxGetPipeStatusMs=2100"))
            default: fatalError("unexpected receive gap")
            }
        }
        precondition(link.empty)
        print("PASS status", scenario)
    }
    print("Offline status:", StatusCase.allCases.count, "passed. No USB access.")
}
