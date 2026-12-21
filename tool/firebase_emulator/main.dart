import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb ||
      Uri.base.scheme != 'http' ||
      Uri.base.host != '127.0.0.1' ||
      Uri.base.port != 7380) {
    throw StateError('Aperçu réservé à http://127.0.0.1:7380/');
  }
  await Firebase.initializeApp(
    options: const FirebaseOptions(
      apiKey: 'demo-key',
      appId: '1:000000000000:web:0000000000000000',
      messagingSenderId: '000000000000',
      projectId: 'demo-calycompta-qa',
      authDomain: '127.0.0.1',
    ),
  );
  final auth = FirebaseAuth.instance;
  await auth.useAuthEmulator('127.0.0.1', 9099);
  final firestore = FirebaseFirestore.instance;
  firestore.useFirestoreEmulator('127.0.0.1', 8080);
  await auth.signOut();
  runApp(
    MaterialApp(
      home: DemoLogin(auth: auth, firestore: firestore),
    ),
  );
}

class DemoLogin extends StatefulWidget {
  const DemoLogin({required this.auth, required this.firestore, super.key});
  final FirebaseAuth auth;
  final FirebaseFirestore firestore;

  @override
  State<DemoLogin> createState() => _DemoLoginState();
}

class _DemoLoginState extends State<DemoLogin> {
  final email = TextEditingController();
  final password = TextEditingController();
  String result = 'En attente de connexion';
  bool busy = false;

  Future<void> connect() async {
    setState(() {
      busy = true;
      result = 'Connexion en cours…';
    });
    String outcome;
    try {
      final identity = await widget.auth.signInWithEmailAndPassword(
        email: email.text.trim(),
        password: password.text,
      );
      final uid = identity.user!.uid;
      final doc = await widget.firestore
          .doc('clubs/calypso/members/$uid')
          .get(const GetOptions(source: Source.server));
      final data = doc.data();
      if (data == null || data['is_test_account'] != true) {
        throw StateError('Profil fictif absent');
      }
      outcome =
          "Connexion réussie · Profil Firestore : ${data['prenom']} ${data['nom']}";
    } on FirebaseException catch (error) {
      outcome = 'Échec de la vérification : ${error.code}';
    } on StateError {
      outcome = 'Profil fictif absent';
    }
    if (!mounted) return;
    setState(() {
      busy = false;
      result = outcome;
    });
  }

  @override
  void dispose() {
    email.dispose();
    password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('CalyMob — Firebase local')),
    body: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          const Text('Projet fictif : demo-calycompta-qa'),
          TextField(
            controller: email,
            decoration: const InputDecoration(labelText: 'Adresse de test'),
          ),
          TextField(
            controller: password,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'Mot de passe de test',
            ),
          ),
          FilledButton(
            onPressed: busy ? null : connect,
            child: const Text('Se connecter'),
          ),
          Text(result),
        ],
      ),
    ),
  );
}
