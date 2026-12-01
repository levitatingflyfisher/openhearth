import 'package:flutter_test/flutter_test.dart';
import 'package:reckon/features/party/domain/entities/ballot.dart';
import 'package:reckon/features/party/domain/entities/party.dart';
import 'package:reckon/features/party/sync/party_crypto.dart';

void main() {
  test('encrypt -> decrypt round-trips a JSON object', () async {
    final gen = await PartyCrypto.generate();
    const data = {'title': 'Dinner', 'options': ['tacos', 'sushi']};

    final blob = await gen.crypto.encryptJson(data);
    final back = await gen.crypto.decryptJson(blob);

    expect(back['title'], 'Dinner');
    expect(back['options'], ['tacos', 'sushi']);
  });

  test('ciphertext does not leak plaintext', () async {
    final gen = await PartyCrypto.generate();
    final blob = await gen.crypto.encryptJson({'secret': 'tacos-vs-sushi'});
    expect(String.fromCharCodes(blob).contains('tacos'), isFalse);
  });

  test('a different key cannot decrypt (authentication fails)', () async {
    final a = await PartyCrypto.generate();
    final b = await PartyCrypto.generate();
    final blob = await a.crypto.encryptJson({'x': 1});

    expect(b.crypto.decryptJson(blob), throwsA(anything));
  });

  test('key string round-trips through fromKeyString', () async {
    final gen = await PartyCrypto.generate();
    final blob = await gen.crypto.encryptJson({'x': 42});

    final restored = PartyCrypto.fromKeyString(gen.keyString);
    expect((await restored.decryptJson(blob))['x'], 42);
  });

  test('explicit AEAD AAD blocks cross-party, cross-slot, and kind transplants',
      () async {
    final gen = await PartyCrypto.generate();
    final partyBlob = await gen.crypto.encryptParty('p1', {'id': 'p1'});
    final ballotBlob =
        await gen.crypto.encryptBallot('p1', 'slot-a', {'id': 'b1'});

    expect((await gen.crypto.decryptParty('p1', partyBlob))['id'], 'p1');
    expect(
      (await gen.crypto.decryptBallot('p1', 'slot-a', ballotBlob))['id'],
      'b1',
    );

    // Transplanting party blob to another party id fails.
    await expectLater(
      gen.crypto.decryptParty('p2', partyBlob),
      throwsA(anything),
    );
    // Transplanting party blob into a ballot slot fails.
    await expectLater(
      gen.crypto.decryptBallot('p1', 'slot-a', partyBlob),
      throwsA(anything),
    );
    // Transplanting ballot blob to another slot or another party fails.
    await expectLater(
      gen.crypto.decryptBallot('p1', 'slot-b', ballotBlob),
      throwsA(anything),
    );
    await expectLater(
      gen.crypto.decryptBallot('p2', 'slot-a', ballotBlob),
      throwsA(anything),
    );
  });

  test('wireBallotId is deterministic HMAC per member without leaking memberId',
      () async {
    final gen1 = await PartyCrypto.generate();
    final gen2 = await PartyCrypto.generate();
    final party = Party(
      id: 'p1',
      title: 'Q',
      options: const [PartyOption(id: 'a', label: 'A')],
      votingMethod: VotingMethod.approval,
      createdAt: DateTime.utc(2026, 1, 1),
    );
    final b1 = Ballot.approval(
      id: Ballot.attributedId('p1', 'member-alice'),
      party: party,
      approvedOptionIds: const ['a'],
      memberId: 'member-alice',
      revision: 1,
    );
    final b2 = Ballot.approval(
      id: Ballot.attributedId('p1', 'member-alice'),
      party: party,
      approvedOptionIds: const ['a'],
      memberId: 'member-alice',
      revision: 2,
    );

    final wire1 = await gen1.crypto.wireBallotId(partyId: 'p1', ballot: b1);
    final wire2 = await gen1.crypto.wireBallotId(partyId: 'p1', ballot: b2);
    final otherPartyWire =
        await gen2.crypto.wireBallotId(partyId: 'p2', ballot: b1);

    expect(wire1, equals(wire2));
    expect(wire1.contains('member-alice'), isFalse);
    expect(wire1, isNot(equals(otherPartyWire)));
  });
}
