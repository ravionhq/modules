# Machine Image

`rvn-machine-image` is a sandbox machine image an organization defines itself. Each deploy builds the image in the module's sandbox pools from its packages and commands, or from a Dockerfile, and makes it the image pipeline steps boot by name.

The module has no stack. A deploy creates no AWS resource of its own: the build lives in each pool's existing store.

See the module's readme in `rvn-machine-image-definition.yml` for what a deploy does, how to use the image, and how to roll back.
