import Foundation
import CryptoKit

// Standalone checks of the production Swift protocol and journal state machine.
// Run using the command in docs/TOKEN_WALLET_SETUP.md. No hosted data is touched.
private struct Fixture: Decodable {
    let project: String
    let user_id: String
    let recipient_id: String
    let wallet_id: String
    let device_id: String
    let recipient_device_id: String
    let issuer_public_key: String
    let issuer_private_key: String
    let sender_private_key: String
    let recipient_private_key: String
    let packet: TokenPacket
    let proof: String
    let proof_nonce: String
}

@MainActor private final class TestSigner: TokenDeviceSigning {
    let deviceID: String
    let key: P256.Signing.PrivateKey
    var publicKey: String { key.publicKey.derRepresentation.base64EncodedString() }
    init(_ id: String, _ privateKey: String) throws {
        deviceID=id; key=try P256.Signing.PrivateKey(derRepresentation: Data(base64Encoded: privateKey)!)
    }
    func sign(_ text: String) throws -> String { try key.signature(for: Data(text.utf8)).rawRepresentation.base64EncodedString() }
}
@MainActor private final class MemoryJournal: TokenJournalPersisting {
    var saved: TokenJournal?
    var fail=false
    func load(userID: String) throws -> TokenJournal? { saved }
    func save(_ journal: TokenJournal) throws {
        if fail { throw TokenError.message("Simulated disk failure") }
        saved=journal
    }
}
@MainActor private final class TestService: TokenWalletServicing {
    let project: String
    var bootstrapResult: TokenBootstrap
    var settlement: TokenServerTransfer?
    var failing=false
    var reserveRequests: [TokenReserveRequest] = []
    var reserveHandler: ((TokenReserveRequest) throws -> TokenSignedAllowance)?
    init(project: String, result: TokenBootstrap) { self.project=project; bootstrapResult=result }
    func bootstrap(deviceID: String, publicKey: String) async throws -> TokenBootstrap {
        if failing { throw TokenError.message("Simulated offline") }; return bootstrapResult
    }
    func reserve(_ request: TokenReserveRequest, deviceID: String) async throws -> TokenSignedAllowance {
        reserveRequests.append(request)
        guard let reserveHandler else { throw TokenError.message("No test reservation configured") }
        return try reserveHandler(request)
    }
    func settle(_ packet: TokenPacket) async throws -> TokenServerTransfer {
        guard !failing, let settlement else { throw TokenError.message("Simulated offline") }; return settlement
    }
}

@main enum TokenProtocolChecks {
    @MainActor static func main() async throws {
        var checks=0
        func expect(_ condition: Bool, _ message: String) {
            precondition(condition,message); checks += 1
        }
        func rejects(_ action: () throws -> Void) {
            do { try action(); preconditionFailure("Expected rejection") } catch { checks += 1 }
        }
        let arguments=CommandLine.arguments
        let fixture=try JSONDecoder().decode(Fixture.self,from: Data(contentsOf: URL(fileURLWithPath: arguments[1])))
        let sender=try TestSigner(fixture.device_id,fixture.sender_private_key)
        let recipient=try TestSigner(fixture.recipient_device_id,fixture.recipient_private_key)
        let issuer=try TestSigner(TokenProtocol.identifier(),fixture.issuer_private_key)
        let packet=fixture.packet
        let payment=try TokenCrypto.payment(packet,issuerKey:fixture.issuer_public_key,project:fixture.project,requireReceipt:true)
        expect(payment.amount==50,"Node signature did not verify in Swift")
        try TokenCrypto.verify(TokenCrypto.proofMessage(nonce:fixture.proof_nonce,device:fixture.recipient_device_id),signature:fixture.proof,publicKey:recipient.publicKey)
        checks += 1
        rejects { try TokenCrypto.verify(TokenCrypto.proofMessage(nonce:TokenProtocol.identifier(),device:fixture.recipient_device_id),signature:fixture.proof,publicKey:recipient.publicKey) }
        let qr=try TokenProtocol.qr(packet.recipient)
        expect(try TokenProtocol.identity(from:qr)==packet.recipient,"QR roundtrip failed")
        for text in ["", "https://example.com", "ravers-token:v2:aaaa", "ravers-token:v1:invalid"] { rejects { _ = try TokenProtocol.identity(from:text) } }
        for amount in ["0","-1","1.2"," 5","5 ","1e2","١٢","1000001",String(repeating:"9",count:100)] { rejects { _ = try TokenProtocol.amount(amount) } }
        expect(try TokenProtocol.amount("500")==500,"Valid token amount rejected")
        let identity=try packet.recipient.value(TokenIdentity.self)
        rejects { _ = try TokenCrypto.identity(packet.recipient,key:fixture.issuer_public_key,project:"wrong") }
        rejects { _ = try TokenCrypto.identity(packet.recipient,key:fixture.issuer_public_key,project:fixture.project,at:Date(timeIntervalSince1970:Double(identity.expires_at+1))) }
        var damaged=packet; damaged.receipt=packet.transfer.signature
        rejects { _ = try TokenCrypto.payment(damaged,issuerKey:fixture.issuer_public_key,project:fixture.project,requireReceipt:true) }
        var wrong=packet; wrong.receipt=nil
        rejects { _ = try TokenCrypto.payment(wrong,issuerKey:fixture.issuer_public_key,project:fixture.project,requireReceipt:true) }
        let plain=Data(repeating:42,count:2000)
        let framed=try TokenFrameDecoder.frame(plain)
        for size in [1,7,20,128,512,4096] {
            var decoder=TokenFrameDecoder(); var output:[Data]=[]
            for start in stride(from:0,to:framed.count,by:size) { output += try decoder.append(framed.subdata(in:start..<min(start+size,framed.count))) }
            expect(output==[plain],"BLE fragmentation failed at \(size)")
        }
        var decoder=TokenFrameDecoder()
        expect(try decoder.append(framed+framed)==[plain,plain],"Coalesced messages failed")
        rejects { var decoder=TokenFrameDecoder(); _ = try decoder.append(Data([0,0,0,0])) }
        rejects { var decoder=TokenFrameDecoder(); _ = try decoder.append(Data([255,255,255,255])) }
        rejects { _ = try TokenFrameDecoder.frame(Data(repeating:0,count:32769)) }

        let wallet=TokenAccount(id:fixture.wallet_id,user_id:fixture.user_id,event_id:"event-1",event_name:"Test Event",ticket_id:TokenProtocol.identifier(),kind:"ticket",balance:500,reserved:300,expires_at:Date.now.addingTimeInterval(86400))
        let allowance=TokenSignedAllowance(document:packet.allowance,spent:0)
        let service=TestService(project:fixture.project,result:TokenBootstrap(issuer_key:fixture.issuer_public_key,identity:packet.sender,snapshot:TokenSnapshot(wallets:[wallet],allowances:[allowance])))
        let memory=MemoryJournal()
        let store=TokenWalletStore(userID:UUID(uuidString:fixture.user_id)!,service:service,persistence:memory,signer:sender,observeNetwork:false)
        await store.load()
        expect(store.identity?.user_id==fixture.user_id,"Wrong cached identity")
        expect(store.offlineAvailable(walletID:wallet.id)==300,"Wrong initial allowance")
        let outgoing=try store.preparePayment(recipient:packet.recipient,walletID:wallet.id,amountText:"50")
        let outgoingPayment=try outgoing.payment()
        expect(store.offlineAvailable(walletID:wallet.id)==250,"Pending debit not reserved")
        expect(try store.preparePayment(recipient:packet.recipient,walletID:wallet.id,amountText:"50").payment().id==outgoingPayment.id,"Interrupted retry created a second debit")
        rejects { _ = try store.preparePayment(recipient:packet.sender,walletID:wallet.id,amountText:"1") }
        rejects { _ = try store.preparePayment(recipient:packet.recipient,walletID:wallet.id,amountText:"251") }
        memory.fail=true
        rejects { _ = try store.preparePayment(recipient:packet.recipient,walletID:wallet.id,amountText:"100") }
        expect(store.transfers.count==1,"Disk failure changed the wallet")
        memory.fail=false
        let restarted=TokenWalletStore(userID:UUID(uuidString:fixture.user_id)!,service:service,persistence:memory,signer:sender,observeNetwork:false)
        expect(restarted.offlineAvailable(walletID:wallet.id)==250,"App restart lost a pending debit")
        let receiverService=TestService(project:fixture.project,result:TokenBootstrap(issuer_key:fixture.issuer_public_key,identity:packet.recipient,snapshot:TokenSnapshot()))
        let receiverMemory=MemoryJournal()
        let receiverStore=TokenWalletStore(userID:UUID(uuidString:fixture.recipient_id)!,service:receiverService,persistence:receiverMemory,signer:recipient,observeNetwork:false)
        await receiverStore.load()
        receiverMemory.fail=true
        rejects { _ = try receiverStore.receive(outgoing) }
        expect(receiverStore.transfers.isEmpty,"Receiver acknowledged without durable storage")
        receiverMemory.fail=false
        let receipt=try receiverStore.receive(outgoing)
        expect(try receiverStore.receive(outgoing)==receipt,"Duplicate delivery changed receipt")
        expect(receiverStore.transfers.count==1,"Duplicate delivery credited twice")
        expect(receiverStore.wallets.isEmpty,"Unverified incoming tokens became spendable")
        let remoteConfirmation=TokenServerTransfer(id:outgoingPayment.id,sender_id:fixture.user_id,recipient_id:fixture.recipient_id,event_id:"event-1",amount:50,status:"confirmed",reason:nil,created_at:.now)
        let lostAckMemory=MemoryJournal(); lostAckMemory.saved=memory.saved
        let remoteService=TestService(project:fixture.project,result:TokenBootstrap(issuer_key:fixture.issuer_public_key,identity:packet.sender,snapshot:TokenSnapshot(wallets:[wallet],allowances:[allowance],transfers:[remoteConfirmation])))
        let lostAckStore=TokenWalletStore(userID:UUID(uuidString:fixture.user_id)!,service:remoteService,persistence:lostAckMemory,signer:sender,observeNetwork:false)
        await lostAckStore.load()
        expect(lostAckStore.entry(outgoingPayment.id)?.state == .confirmed,"Lost acknowledgment couldn't reconcile from receiver-only settlement")
        for (amount,sequence) in [(10,1),(251,2)] {
            let duplicate=TokenPayment(project:fixture.project,id:TokenProtocol.identifier(),sender_id:fixture.user_id,recipient_id:fixture.recipient_id,sender_device_id:fixture.device_id,recipient_device_id:fixture.recipient_device_id,wallet_id:wallet.id,event_id:"event-1",allowance_id:payment.allowance_id,amount:amount,sequence:sequence)
            let duplicatePacket=TokenPacket(sender:packet.sender,recipient:packet.recipient,allowance:packet.allowance,transfer:try sender.document(duplicate))
            rejects { _ = try receiverStore.receive(duplicatePacket) }
        }
        try restarted.acknowledge(id:outgoingPayment.id,receipt:receipt)
        expect(restarted.entry(outgoingPayment.id)?.state == .delivered,"Receiver receipt not saved")
        service.failing=true
        await restarted.load()
        expect(restarted.entry(outgoingPayment.id)?.state == .delivered,"Offline transfer incorrectly showed success")
        service.failing=false
        service.settlement=TokenServerTransfer(id:outgoingPayment.id,sender_id:fixture.user_id,recipient_id:fixture.recipient_id,event_id:"event-1",amount:50,status:"confirmed",reason:nil,created_at:.now)
        await restarted.load()
        expect(restarted.entry(outgoingPayment.id)?.state == .confirmed,"Server settlement not reflected")
        receiverService.settlement=service.settlement
        let receivedWallet=TokenAccount(id:TokenProtocol.identifier(),user_id:fixture.recipient_id,event_id:"event-1",event_name:"Test Event",ticket_id:nil,kind:"received",balance:50,reserved:0,expires_at:Date.now.addingTimeInterval(86400))
        receiverService.bootstrapResult=TokenBootstrap(issuer_key:fixture.issuer_public_key,identity:packet.recipient,snapshot:TokenSnapshot(wallets:[receivedWallet]))
        await receiverStore.load()
        expect(receiverStore.entry(outgoingPayment.id)?.state == .confirmed,"Receiver couldn't settle while sender was offline")
        expect(receiverStore.wallets.first?.available()==50,"Confirmed incoming tokens were not available")
        var loseResponse=true
        let originalAllowance=try packet.allowance.value(TokenAllowance.self)
        service.reserveHandler = { request in
            let value=TokenAllowance(version:1,kind:"allowance",project:fixture.project,id:request.id,user_id:fixture.user_id,device_id:fixture.device_id,wallet_id:wallet.id,event_id:"event-1",amount:request.amount,expires_at:originalAllowance.expires_at,redeem_until:originalAllowance.redeem_until,received_expires_at:originalAllowance.received_expires_at)
            let signed=TokenSignedAllowance(document:try issuer.document(value),spent:0)
            let account=TokenAccount(id:wallet.id,user_id:wallet.user_id,event_id:wallet.event_id,event_name:wallet.event_name,ticket_id:wallet.ticket_id,kind:wallet.kind,balance:500,reserved:400,expires_at:wallet.expires_at)
            service.bootstrapResult=TokenBootstrap(issuer_key:fixture.issuer_public_key,identity:packet.sender,snapshot:TokenSnapshot(wallets:[account],allowances:[allowance,signed]))
            if loseResponse { loseResponse=false; throw TokenError.message("Reservation saved, response lost") }
            return signed
        }
        do {
            try await restarted.prepareOffline(walletID:wallet.id,amountText:"100")
            preconditionFailure("Expected a lost reservation response")
        } catch { checks += 1 }
        let savedRequest=memory.saved?.reserveRequest
        expect(savedRequest != nil,"Uncertain reservation ID was not persisted")
        let afterReservationRestart=TokenWalletStore(userID:UUID(uuidString:fixture.user_id)!,service:service,persistence:memory,signer:sender,observeNetwork:false)
        await afterReservationRestart.load()
        expect(service.reserveRequests.count==2 && service.reserveRequests[0].id==service.reserveRequests[1].id,"Reservation retry locked tokens twice")
        expect(afterReservationRestart.journal.reserveRequest==nil,"Reservation retry did not recover")
        expect(afterReservationRestart.wallets.first?.available()==100,"Prepared tokens were still shown as online spendable")
        #if DEBUG
        let demoDirectory=URL(fileURLWithPath:"/private/tmp/ravers-demo-checks/"+TokenProtocol.identifier(),isDirectory:true)
        let demoSenderService=try TokenDemoWalletService(userID:fixture.user_id,signer:sender,displayName:"Demo Sender",directory:demoDirectory)
        let demoReceiverService=try TokenDemoWalletService(userID:fixture.recipient_id,signer:recipient,displayName:"Demo Receiver",directory:demoDirectory)
        try await demoSenderService.grantDemoTokens()
        try await demoSenderService.grantDemoTokens()
        let demoSender=TokenWalletStore(userID:UUID(uuidString:fixture.user_id)!,service:demoSenderService,persistence:MemoryJournal(),signer:sender,observeNetwork:false)
        let demoReceiver=TokenWalletStore(userID:UUID(uuidString:fixture.recipient_id)!,service:demoReceiverService,persistence:MemoryJournal(),signer:recipient,observeNetwork:false)
        await demoSender.load(); await demoReceiver.load()
        expect(demoSender.wallets.count==1 && demoSender.wallets[0].balance==200,"Demo wasn't credited exactly 200 once")
        expect(demoReceiver.wallets.isEmpty,"Receiving a demo QR unexpectedly minted credits")
        let demoWallet=demoSender.wallets[0]
        try await demoSender.prepareOffline(walletID:demoWallet.id,amountText:"200")
        expect(demoSender.offlineAvailable(walletID:demoWallet.id)==200,"Demo credits weren't ready offline")
        let demoQR=demoReceiver.receiveQR!
        let (demoIdentity,_)=try demoSender.recipient(from:demoQR)
        rejects { _ = try store.recipient(from:demoQR) }
        let demoPacket=try demoSender.preparePayment(recipient:demoIdentity,walletID:demoWallet.id,amountText:"50")
        let demoID=try demoPacket.payment().id
        // Exercise the exact production BLE envelope and framing without a radio.
        func wire(_ message: TokenBLEMessage, mtu: Int) throws -> TokenBLEMessage {
            let framed = try TokenFrameDecoder.frame(JSONEncoder().encode(message))
            var decoder = TokenFrameDecoder()
            var frames: [Data] = []
            for start in stride(from: 0, to: framed.count, by: mtu) {
                frames += try decoder.append(framed.subdata(in: start..<min(start + mtu, framed.count)))
            }
            expect(frames.count == 1, "Simulated BLE message wasn't reassembled exactly once")
            return try JSONDecoder().decode(TokenBLEMessage.self, from: frames[0])
        }
        let nonce = TokenProtocol.identifier()
        let challenge = try wire(TokenBLEMessage(type: "challenge", nonce: nonce, device_id: recipient.deviceID), mtu: 20)
        let proof = try demoReceiver.signProof(nonce: challenge.nonce!, device: challenge.device_id!)
        let proofResponse = try wire(TokenBLEMessage(type: "proof", nonce: nonce, device_id: recipient.deviceID, signature: proof), mtu: 20)
        try TokenCrypto.verify(TokenCrypto.proofMessage(nonce: nonce, device: recipient.deviceID), signature: proofResponse.signature!, publicKey: recipient.publicKey)
        rejects { _ = try demoReceiver.signProof(nonce: nonce, device: sender.deviceID) }
        let delivered = try wire(TokenBLEMessage(type: "payment", packet: demoPacket), mtu: 20)
        expect(delivered.packet == demoPacket, "Simulated BLE changed signed payment bytes")
        let demoReceipt=try demoReceiver.receive(delivered.packet!)
        let acknowledgment = try wire(TokenBLEMessage(type: "receipt", signature: demoReceipt, transfer_id: demoID), mtu: 20)
        expect(acknowledgment.transfer_id == demoID, "Receipt was associated with the wrong transfer")
        try demoSender.acknowledge(id:demoID,receipt:acknowledgment.signature!)
        await demoSender.load()
        for _ in 0..<10 where demoReceiver.entry(demoID)?.state != .confirmed { await demoReceiver.load(); await Task.yield() }
        expect(demoSender.entry(demoID)?.state == .confirmed,"Demo sender didn't complete")
        expect(demoReceiver.entry(demoID)?.state == .confirmed,"Demo receiver didn't complete")
        expect(demoSender.wallets[0].balance==150,"Demo sender didn't deduct 50")
        expect(demoReceiver.wallets.first?.balance==50,"Demo receiver didn't receive 50")
        expect(demoSender.offlineAvailable(walletID:demoWallet.id)==150,"Demo offline allowance wasn't updated")
        var acknowledgedDemo=demoPacket; acknowledgedDemo.receipt=demoReceipt
        _ = try await demoSenderService.settle(acknowledgedDemo)
        _ = try await demoReceiverService.settle(acknowledgedDemo)
        await demoSender.load(); await demoReceiver.load()
        expect(demoSender.wallets[0].balance==150 && demoReceiver.wallets[0].balance==50,"Demo replay changed balances twice")
        let reopenedDemo=try TokenDemoWalletService(userID:fixture.user_id,signer:sender,displayName:"Demo Sender",directory:demoDirectory)
        try await reopenedDemo.grantDemoTokens()
        let restored=try await reopenedDemo.bootstrap(deviceID:sender.deviceID,publicKey:sender.publicKey)
        expect(restored.snapshot.wallets[0].balance==150,"Reopening the demo minted another 200")
        expect(restored.snapshot.transfers.count==1,"Demo history wasn't persisted")
        // Send the remaining 150, including a lost-ack retry, then return tokens.
        let finalPacket = try demoSender.preparePayment(recipient: demoIdentity, walletID: demoWallet.id, amountText: "150")
        let finalID = try finalPacket.payment().id
        let finalReceipt = try demoReceiver.receive(try wire(TokenBLEMessage(type: "payment", packet: finalPacket), mtu: 185).packet!)
        expect(try demoSender.preparePayment(recipient: demoIdentity, walletID: demoWallet.id, amountText: "150").payment().id == finalID, "Lost ack generated another debit")
        expect(try demoReceiver.receive(finalPacket) == finalReceipt, "Lost-ack retry didn't return the saved receipt")
        try demoSender.acknowledge(id: finalID, receipt: finalReceipt)
        await demoSender.load(); await demoReceiver.load()
        expect(demoSender.wallets[0].balance == 0 && demoSender.offlineAvailable(walletID: demoWallet.id) == 0, "Sending the full balance didn't reach zero")
        expect(demoReceiver.wallets[0].balance == 200, "Two transfers didn't conserve the 200 credits")
        rejects { _ = try demoSender.preparePayment(recipient: demoIdentity, walletID: demoWallet.id, amountText: "1") }
        let demoReceivedWallet = demoReceiver.wallets[0]
        try await demoReceiver.prepareOffline(walletID: demoReceivedWallet.id, amountText: "25")
        let (returnIdentity, _) = try demoReceiver.recipient(from: demoSender.receiveQR!)
        let returnPacket = try demoReceiver.preparePayment(recipient: returnIdentity, walletID: demoReceivedWallet.id, amountText: "25")
        let returnID = try returnPacket.payment().id
        let returnReceipt = try demoSender.receive(try wire(TokenBLEMessage(type: "payment", packet: returnPacket), mtu: 512).packet!)
        try demoReceiver.acknowledge(id: returnID, receipt: returnReceipt)
        await demoReceiver.load(); await demoSender.load()
        expect(demoReceiver.wallets[0].balance == 175, "Return transfer didn't deduct the former receiver")
        expect(demoSender.wallets.filter { $0.kind == "received" }.first?.balance == 25, "Former sender couldn't receive via its own QR")
        expect(demoSender.wallets.reduce(0) { $0 + $1.balance } + demoReceiver.wallets.reduce(0) { $0 + $1.balance } == 200, "Bidirectional transfer changed the token supply")
        expect(demoSender.wallets.filter { $0.kind == "received" }.first?.expires_at == demoReceivedWallet.expires_at, "Forwarding extended the original expiry")
        #endif
        // Resigning malicious fields cannot change event/amount/allowance scope.
        let forged=TokenPayment(project:fixture.project,id:TokenProtocol.identifier(),sender_id:fixture.user_id,recipient_id:fixture.recipient_id,sender_device_id:fixture.device_id,recipient_device_id:fixture.recipient_device_id,wallet_id:wallet.id,event_id:"event-2",allowance_id:payment.allowance_id,amount:10,sequence:2)
        let forgedPacket=TokenPacket(sender:packet.sender,recipient:packet.recipient,allowance:packet.allowance,transfer:try sender.document(forged))
        rejects { _ = try receiverStore.receive(forgedPacket) }
        let message="swift-to-webcrypto-signature"
        let output=["message":message,"signature":try sender.sign(message)]
        try JSONEncoder().encode(output).write(to:URL(fileURLWithPath:arguments[2]))
        _ = issuer // Retain key-import coverage for server PKCS8 representation.
        print("PASS: \(checks) Swift protocol/store checks (cross-runtime signatures, QR, amounts, framing, disk failure, restart, duplicate delivery, pending and confirmed states).")
    }
}
