import 'package:flutter_test/flutter_test.dart';
import 'package:calymob/models/cotisation/cotisation_models.dart';

void main() {
  test('only members and instructors can switch within their own pair', () {
    expect(selectableMembershipCategories('membre_1ere'),
        {'membre_1ere', 'membre_2e'});
    expect(selectableMembershipCategories('membre_2e'),
        {'membre_1ere', 'membre_2e'});
    expect(selectableMembershipCategories('instructeur_oa'),
        {'instructeur_oa', 'instructeur_2e'});
    expect(selectableMembershipCategories('instructeur_2e'),
        {'instructeur_oa', 'instructeur_2e'});
    expect(selectableMembershipCategories('nageur'), {'nageur'});
    expect(selectableMembershipCategories('ancien_instructeur'),
        {'ancien_instructeur'});
  });
}
