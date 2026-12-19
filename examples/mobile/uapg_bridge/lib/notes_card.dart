/// The Mobile App Card of the example notes app, shared by the Flutter app
/// and the command-line end-to-end check.
library;

const notesAppId = 'dev.baryonlabs.uapg_notes';

Map<String, Object?> notesCard({String platform = 'android'}) => {
      'uapgMobile': '0.1',
      'app': {
        'platform': platform,
        // iOS ids are <TeamID>.<bundleID>; the team id here is a placeholder.
        'id': platform == 'ios' ? 'ABCDE12345.$notesAppId' : notesAppId,
        'name': 'UAPG Notes',
        'version': '0.3.0',
      },
      'functions': [
        {
          'id': 'createNote',
          'title': 'Create note',
          'description': 'Create a note with a title and an optional body.',
          'inputSchema': {
            'type': 'object',
            'properties': {
              'title': {'type': 'string', 'minLength': 1, 'maxLength': 200},
              'body': {'type': 'string'},
            },
            'required': ['title'],
            'additionalProperties': false,
          },
          'outputSchema': {
            'type': 'object',
            'properties': {
              'noteId': {'type': 'string'}
            }
          },
          'effects': {'changes': 'reversible', 'personalData': true},
          'confirmation': 'device',
          'binding': platform == 'ios'
              ? {'kind': 'appintent', 'intent': 'CreateNoteIntent'}
              : {
                  'kind': 'appfunction',
                  'functionId': '$notesAppId.NoteFunctions#createNote'
                },
        },
        {
          'id': 'listNotes',
          'description': 'List note titles.',
          'inputSchema': {'type': 'object', 'properties': {}},
          'effects': {'changes': 'none', 'personalData': true},
          'binding': {'kind': 'handler'},
        },
      ],
    };
