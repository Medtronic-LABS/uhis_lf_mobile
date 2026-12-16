/// Pull-merge rule shared by the household and member DAOs: the server's
/// value when it has one, else the value this phone already stored. Used for
/// fields the server never returns (village names, registrar), so a pull does
/// not blank them.
String? keepStoredIfMissing(String? incoming, String? stored) =>
    (incoming != null && incoming.trim().isNotEmpty) ? incoming : stored;
