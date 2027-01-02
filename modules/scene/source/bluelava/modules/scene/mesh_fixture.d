// SPDX-License-Identifier: MIT
module bluelava.modules.scene.mesh_fixture;

/// Hip drives two skinned triangles, each with Smile and Blink channels.
enum detailsGltf = `{
  "asset": {
    "version": "2.0"
  },
  "scene": 0,
  "scenes": [
    {
      "nodes": [
        0,
        1,
        2
      ]
    }
  ],
  "nodes": [
    {
      "name": "Hip"
    },
    {
      "name": "Near",
      "mesh": 0,
      "skin": 0
    },
    {
      "name": "Far",
      "mesh": 1,
      "skin": 0
    }
  ],
  "skins": [
    {
      "joints": [
        0
      ],
      "skeleton": 0
    }
  ],
  "meshes": [
    {
      "name": "Body",
      "weights": [
        0,
        0
      ],
      "extras": {
        "targetNames": [
          "Smile",
          "Blink"
        ]
      },
      "primitives": [
        {
          "attributes": {
            "POSITION": 0,
            "JOINTS_0": 3,
            "WEIGHTS_0": 4
          },
          "targets": [
            {
              "POSITION": 5
            },
            {
              "POSITION": 6
            }
          ]
        }
      ]
    },
    {
      "name": "Proxy",
      "weights": [
        0,
        0
      ],
      "extras": {
        "targetNames": [
          "Smile",
          "Blink"
        ]
      },
      "primitives": [
        {
          "attributes": {
            "POSITION": 0,
            "JOINTS_0": 3,
            "WEIGHTS_0": 4
          },
          "targets": [
            {
              "POSITION": 5
            },
            {
              "POSITION": 6
            }
          ]
        }
      ]
    }
  ],
  "animations": [
    {
      "name": "Slide",
      "channels": [
        {
          "sampler": 0,
          "target": {
            "node": 0,
            "path": "translation"
          }
        }
      ],
      "samplers": [
        {
          "input": 1,
          "output": 2
        }
      ]
    }
  ],
  "buffers": [
    {
      "byteLength": 200,
      "uri": "data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAAAAAAAAAAgD8AAAAAAAAAAAAAAAAAAIBAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIA/AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAAAAAAAAAAAAAAAIA/AAAAAAAAAAAAAIA/AAAAAAAAAAAAAIA/AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAACAPwAAAAAAAAAAAACAPwAAAAA="
    }
  ],
  "bufferViews": [
    {
      "buffer": 0,
      "byteOffset": 0,
      "byteLength": 36
    },
    {
      "buffer": 0,
      "byteOffset": 36,
      "byteLength": 8
    },
    {
      "buffer": 0,
      "byteOffset": 44,
      "byteLength": 24
    },
    {
      "buffer": 0,
      "byteOffset": 68,
      "byteLength": 12
    },
    {
      "buffer": 0,
      "byteOffset": 80,
      "byteLength": 48
    },
    {
      "buffer": 0,
      "byteOffset": 128,
      "byteLength": 36
    },
    {
      "buffer": 0,
      "byteOffset": 164,
      "byteLength": 36
    }
  ],
  "accessors": [
    {
      "bufferView": 0,
      "componentType": 5126,
      "count": 3,
      "type": "VEC3",
      "min": [
        0,
        0,
        0
      ],
      "max": [
        1,
        1,
        0
      ]
    },
    {
      "bufferView": 1,
      "componentType": 5126,
      "count": 2,
      "type": "SCALAR",
      "min": [
        0
      ],
      "max": [
        1
      ]
    },
    {
      "bufferView": 2,
      "componentType": 5126,
      "count": 2,
      "type": "VEC3"
    },
    {
      "bufferView": 3,
      "componentType": 5121,
      "count": 3,
      "type": "VEC4"
    },
    {
      "bufferView": 4,
      "componentType": 5126,
      "count": 3,
      "type": "VEC4"
    },
    {
      "bufferView": 5,
      "componentType": 5126,
      "count": 3,
      "type": "VEC3",
      "min": [
        1,
        0,
        0
      ],
      "max": [
        1,
        0,
        0
      ]
    },
    {
      "bufferView": 6,
      "componentType": 5126,
      "count": 3,
      "type": "VEC3",
      "min": [
        0,
        1,
        0
      ],
      "max": [
        0,
        1,
        0
      ]
    }
  ]
}`;
