import Foundation

enum HIDReport: Equatable {
    case mouse(UInt8,Int8,Int8,Int8)
    case keyboard(UInt8,[UInt8])
    var index: UInt16 {
        switch self { case .mouse: return 3; case .keyboard: return 4 }
    }
    var bytes: [UInt8] {
        switch self {
        case let .mouse(buttons,x,y,wheel):
            return [0x20 | (buttons & 7),UInt8(bitPattern:x),UInt8(bitPattern:y),UInt8(bitPattern:wheel)]
        case let .keyboard(mods,keys):
            return [mods,0]+Array(keys.prefix(6))+Array(repeating:0,count:max(0,6-keys.count))
        }
    }
}

// Routing is local by default. Only a fresh grant for the current request can enable HID.
final class SwitchState {
    private(set) var wants = false
    private(set) var active = false
    private var lease = 0.0
    private var held = [UInt8]()
    private var modifiers: UInt8 = 0
    private var buttons: UInt8 = 0
    private var pendingCaps: (device: UInt64, start: UInt64)?
    private var physicalMods: UInt8 = 0
    private(set) var grants = 0, returns = 0
    let send: (HIDReport) throws -> Void
    private let hold: () -> Void
    private(set) var shortSent=0, longSent=0
    init(hold:@escaping () -> Void = {}, _ send: @escaping (HIDReport) throws -> Void) {
        self.hold=hold
        self.send=send
    }
    func toggle() {
        if wants || active { local() } else { wants=true }
    }
    func grant(now: Double, accepted: Bool) {
        guard accepted, wants else { local(); return }
        if !active { grants += 1 }
        active=true
        lease=now+1.5
    }
    func check(now: Double, focused: Bool) {
        if !focused || (active && now >= lease) { local() }
    }
    func local() {
        wants=false
        guard active else { return }
        active=false
        returns += 1
        held.removeAll()
        buttons=0
        modifiers=0
        pendingCaps=nil
        physicalMods=0
        try? send(.keyboard(0,[]))
        try? send(.mouse(0,0,0,0))
    }
    // Only accept one unmodified Caps Lock gesture from the same device.
    // A release without a press in this lease must never toggle anything.
    func caps(down: Bool, device: UInt64, nanos: UInt64) throws {
        guard active, held.isEmpty, physicalMods == 0, modifiers == 0, buttons == 0 else {
            pendingCaps=nil
            return
        }
        if down {
            if pendingCaps == nil { pendingCaps=(device,nanos) }
            return
        }
        guard let start=pendingCaps, start.device==device else { return }
        pendingCaps=nil
        guard nanos>=start.start, nanos-start.start<=10_000_000_000 else { return }
        if nanos-start.start >= 500_000_000 {
            try send(.keyboard(0,[0x39]))
        } else {
            // Windows IME is configured by the owner to switch on a lone Shift.
            try send(.keyboard(2,[]))
        }
        hold()
        try send(.keyboard(0,[]))
        if nanos-start.start >= 500_000_000 { longSent+=1 } else { shortSent+=1 }
    }

    private func setMods(_ value: UInt8) throws {
        if modifiers != value {
            modifiers=value
            try send(.keyboard(value,held))
        }
    }
    func key(_ usage: UInt8?, down: Bool, mods: UInt8) throws {
        guard active else { return }
        if usage == nil && physicalMods==mods { return }
        pendingCaps=nil
        physicalMods=mods
        if usage == nil {
            // Hold a bare Shift locally until the first real chord.
            if mods==2 && modifiers==0 && held.isEmpty && buttons==0 { return }
            try setMods(mods)
            return
        }
        if let k=usage {
            guard k>=4 && k<=115 && k != 57 && k != 58 && k != 41 else { return }
            if down && !held.contains(k) {
                guard held.count<6 else { local();return }
                held.append(k)
            } else if !down { held.removeAll { $0==k } }
        }
        modifiers=mods
        try send(.keyboard(modifiers,held))
    }
    func button(_ number:Int,down:Bool) throws {
        guard active, (0...2).contains(number) else { return }
        let bit = UInt8(1 << number)
        try mouse(down ? buttons | bit : buttons & ~bit,0,0,0)
    }
    func mouse(_ mask: UInt8?, _ x: Int, _ y: Int, _ wheel: Int) throws {
        guard active else { return }
        if mask != nil || wheel != 0 {
            pendingCaps=nil
            try setMods(physicalMods)
        }
        if let mask { buttons=mask&7 }
        try send(.mouse(buttons,Int8(clamping:x),Int8(clamping:y),Int8(clamping:wheel)))
    }
}

// USB protocol verification only. Never creates the HID adapter or accesses a desktop.
final class SwitchProbe: SwitchOwner {
    let simulated: Bool
    private var grants=0, returns=0, denied=0
    private var remote=false
    init(simulated: Bool) { self.simulated=simulated }
    func pump() {}
    func request(sequence: UInt32, last: Bool) -> UInt8 {
        [0,1,1,0,1,0,0,2][Int(sequence)-1]
    }
    func acknowledge(request: UInt8, response: UInt8) throws {
        if response==3 { denied += 1 }
        if !remote && response==1 { grants += 1 }
        if remote && response != 1 { returns += 1 }
        remote=response==1
        if request==2 {
            if simulated && (grants != 2 || returns != 2 || denied != 0) { throw TrialError.unexpectedInput }
            print("W3 protocol grants=\(grants) returns=\(returns) denied=\(denied) HID=disabled")
        }
    }
    func local() { remote=false }
}

func switchTests() throws {
    var reports=[HIDReport]()
    let s=SwitchState { reports.append($0) }
    s.toggle()
    try s.key(4,down:true,mods:0)
    precondition(reports.isEmpty)
    s.grant(now:0,accepted:false)
    precondition(!s.wants && !s.active)
    s.toggle();s.grant(now:1,accepted:true)
    try s.key(58,down:true,mods:0)
    try s.key(41,down:true,mods:0)
    precondition(reports.isEmpty)
    try s.key(4,down:true,mods:2)
    precondition(reports.last?.bytes == [2,0,4,0,0,0,0,0])
    try s.mouse(1,-260,14,1)
    precondition(reports.last?.bytes == [33,128,14,1])
    try s.button(1,down:true)
    precondition(reports.last?.bytes == [35,0,0,0])
    try s.button(0,down:false)
    precondition(reports.last?.bytes == [34,0,0,0])
    try s.button(1,down:false)
    precondition(reports.last?.bytes == [32,0,0,0])
    s.check(now:2.5,focused:true)
    precondition(!s.active && reports.suffix(2).elementsEqual([.keyboard(0,[]),.mouse(0,0,0,0)]))
    s.toggle();s.grant(now:3,accepted:true)
    s.check(now:3,focused:false)
    precondition(!s.active && s.returns==2)
    s.toggle();s.toggle();s.grant(now:4,accepted:true)
    precondition(!s.active)
    s.toggle();s.grant(now:5,accepted:true)
    for k in UInt8(4)...10 { try s.key(k,down:true,mods:0) }
    precondition(!s.active && reports.last == .mouse(0,0,0,0))
    precondition(usages[122] == nil && usages[53] == nil && usages[0] == 4)
    try checkMacGestures()
    print("PASS W3 lease, focus, no input before grant, F1/Esc, release")
}

private func checkMacGestures() throws {
    var reports=[HIDReport]()
    var pauses=[Int]()
    let s=SwitchState(hold:{ pauses.append(reports.count) }) { reports.append($0) }
    func edge(_ down:Bool,_ t:UInt64,_ device:UInt64=1) throws {
        try s.caps(down:down,device:device,nanos:t)
    }
    let up=HIDReport.keyboard(0,[])
    let shift=HIDReport.keyboard(2,[])
    let lock=HIDReport.keyboard(0,[57])
    try edge(true,0)
    s.toggle();s.grant(now:1,accepted:true)
    try edge(false,10)
    try s.key(nil,down:false,mods:2)
    try s.key(nil,down:false,mods:0)
    try s.key(57,down:true,mods:0)
    precondition(reports.isEmpty)
    try edge(true,0);try s.key(nil,down:false,mods:0);try edge(false,499_999_999);try edge(false,500_000_000)
    precondition(reports == [shift,up])
    try edge(true,1);try edge(true,300_000_000);try edge(false,500_000_001)
    precondition(reports == [shift,up,lock,up])
    precondition(pauses==[1,3] && s.longSent==1 && s.shortSent==1)
    try edge(true,2);try edge(false,10,2);try edge(false,1)
    try edge(true,0);try edge(false,10_000_000_001)
    precondition(reports.count==4)
    reports.removeAll()
    try s.key(nil,down:false,mods:2)
    try s.key(4,down:true,mods:2)
    try s.key(4,down:false,mods:2)
    try s.key(nil,down:false,mods:0)
    precondition(reports == [.keyboard(2,[4]),shift,up])
    reports.removeAll()
    try s.key(nil,down:false,mods:2)
    try s.mouse(nil,5,0,0)
    try s.key(nil,down:false,mods:0)
    precondition(reports == [.mouse(0,5,0,0)])
    try s.key(nil,down:false,mods:2)
    try s.button(0,down:true)
    try s.button(0,down:false)
    try s.key(nil,down:false,mods:0)
    precondition(reports.suffix(4).elementsEqual([shift,.mouse(1,0,0,0),.mouse(0,0,0,0),up]))
    try edge(true,1);s.local()
    let count=reports.count
    s.toggle();s.grant(now:2,accepted:true)
    try edge(false,900_000_001)
    precondition(reports.count==count)
    try edge(true,0);try s.key(5,down:true,mods:0);try s.key(5,down:false,mods:0)
    try edge(false,900_000_001)
    precondition(reports.suffix(2).elementsEqual([.keyboard(0,[5]),up]))
    print("PASS Mac caps tap/hold, lone Shift, key and mouse chords, duplicate, focus and F1")
}
