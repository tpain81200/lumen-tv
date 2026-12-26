import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:lumen_core/now/teams.dart';

/// Makes lib/now/team_list.dart again from ESPN's public team lists. Run it in
/// lumen_core/ when teams change (promotions, moves): dart run tool/update_teams.dart
Future<void> main() async {
  final out = StringBuffer('// Made by tool/update_teams.dart.\n\n'
      "/// Teams by league: name, short names, logo and colour.\nconst teamListJson = r'''\n{");
  var first = true;
  for (final g in Teams(const {}).leagues) {
    final r = await http.get(Uri.parse(
        'https://site.api.espn.com/apis/site/v2/sports/${g.id}/teams?limit=1000'));
    final teams = r.statusCode == 200 ? Teams.parseTeams(jsonDecode(utf8.decode(r.bodyBytes))) : [];
    if (teams.isEmpty) {
      stderr.writeln('${g.id}: nothing came back (${r.statusCode}); list left as it was');
      exit(1);
    }
    out.write('${first ? '' : ','}\n${jsonEncode(g.id)}: [\n${teams.map(jsonEncode).join(',\n')}\n]');
    first = false;
    stdout.writeln('${g.id}: ${teams.length}');
  }
  out.write("\n}\n''';\n");
  await File('lib/now/team_list.dart').writeAsString('$out');
}
