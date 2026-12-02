// A fake service for the tests: every request goes to a function, without the network.

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// A request as the fake service saw it, header values decoded from their UTF-8 bytes.
class Seen {
  final String method;

  /// The path and query, as sent (percent-encoded).
  final String path;

  /// Header names in lower case.
  final Map<String, String> headers;
  final String? raw;

  Seen(this.method, this.path, this.headers, this.raw);

  Object? get body => raw == null ? null : jsonDecode(raw!);
}

/// What the fake answers: a status, a body and headers, or a failure to connect.
sealed class Answer {}

class Reply extends Answer {
  final int status;
  final String body;
  final Map<String, String> headers;

  Reply(this.status, [this.body = '', this.headers = const {}]);
}

class Fail extends Answer {}

/// A client whose every request is answered by [route]; requests are recorded in [seen].
http.Client fakeHttp(List<Seen> seen, Answer Function(Seen) route) => MockClient((request) async {
  final raw = request.bodyBytes.isEmpty ? null : utf8.decode(request.bodyBytes);
  final s = Seen(
    request.method,
    request.url.path + (request.url.hasQuery ? '?${request.url.query}' : ''),
    {
      for (final MapEntry(:key, :value) in request.headers.entries)
        key.toLowerCase(): utf8.decode(latin1.encode(value)),
    },
    raw,
  );
  seen.add(s);
  return switch (route(s)) {
    Reply(:final status, :final body, :final headers) => http.Response(
      body,
      status,
      headers: {'content-type': 'application/json', ...headers},
    ),
    Fail() => throw http.ClientException('connection refused'),
  };
});
