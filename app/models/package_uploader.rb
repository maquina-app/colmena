# frozen_string_literal: true

# A person who uploaded a version's exact bytes again (PackageVersion.receive!). They count as an
# uploader: they can't be the second person who approves or declines it.
class PackageUploader < ActiveRecord::Base
  belongs_to :package_version
  belongs_to :user
end
