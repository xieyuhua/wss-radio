import 'package:flutter_test/flutter_test.dart';
import 'package:wss_radio/widgets/agent_message.dart';

void main() {
  test('fmtDuration covers ms / s / m / h', () {
    expect(fmtDuration(0), '0ms');
    expect(fmtDuration(850), '850ms');
    expect(fmtDuration(1000), '1.0s');
    expect(fmtDuration(3900), '3.9s');
    expect(fmtDuration(60000), '1m');
    expect(fmtDuration(72000), '1m 12s');
    expect(fmtDuration(3600000), '1h');
    expect(fmtDuration(3900000), '1h 5m');
    expect(fmtDuration(3930000), '1h 5m 30s');
  });

  test('fmtElapsed keeps ms below a second', () {
    expect(fmtElapsed(120), '120ms');
    expect(fmtElapsed(1500), '1.5s');
    expect(fmtElapsed(72000), '1m 12s');
  });
}
